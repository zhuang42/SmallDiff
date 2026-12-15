@preconcurrency import AVFoundation
import Foundation
import SmallDiffCore
#if canImport(Speech)
@preconcurrency import Speech
#endif

/// Shared Apple On-Device `VoiceDictationSession` implementation used by BOTH macOS and iOS.
///
/// - On macOS 26+ / iOS 26+: uses Apple's native `SpeechAnalyzer` + `SpeechTranscriber`
///   when available for the requested locale (fully offline, structured `AsyncSequence` results).
/// - On macOS 14–25 / iOS 18–25 (or devices/locales without `SpeechTranscriber` assets):
///   uses Apple's on-device `SFSpeechRecognizer` (`requiresOnDeviceRecognition = true`).
///
/// Consumes the exact same 16 kHz mono little-endian PCM16 chunks as `GeminiLiveDictationSession`,
/// keeping macOS and iOS recorders completely decoupled from backend speech frameworks.
actor AppleOnDeviceDictationSession: VoiceDictationSession {
    private let request: VoiceDictationRequest
    private var backend: (any VoiceDictationSession)?
    private var pendingChunks: [Data] = []
    private var isCancelled = false

    init(request: VoiceDictationRequest) {
        self.request = request
    }

    static func makeProvider(
        cloudClient: any VoiceTranscriptionClient = CloudVoiceClient()
    ) -> DefaultVoiceDictationProvider {
        DefaultVoiceDictationProvider(
            cloudClient: cloudClient,
            onDeviceSessionFactory: { request in
                AppleOnDeviceDictationSession(request: request)
            }
        )
    }

    func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
        guard !isCancelled else { throw VoiceError.cancelled }

        let chosenBackend = try await resolveBackend()
        guard !isCancelled else {
            await chosenBackend.cancel()
            throw VoiceError.cancelled
        }

        self.backend = chosenBackend
        try await chosenBackend.start(onEvent: onEvent)

        if !pendingChunks.isEmpty {
            let buffered = pendingChunks
            pendingChunks.removeAll(keepingCapacity: false)
            for chunk in buffered {
                await chosenBackend.feedPCM16(chunk)
            }
        }
    }

    func feedPCM16(_ pcmData: Data) async {
        guard !isCancelled, !pcmData.isEmpty else { return }
        if let backend {
            await backend.feedPCM16(pcmData)
        } else {
            pendingChunks.append(pcmData)
        }
    }

    func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        guard !isCancelled else { throw VoiceError.cancelled }
        guard let backend else {
            throw VoiceError.invalidConfiguration("Apple On-Device speech session was not started.")
        }
        self.backend = nil
        pendingChunks.removeAll(keepingCapacity: false)
        return try await backend.finish(audioDurationSeconds: audioDurationSeconds)
    }

    func cancel() async {
        isCancelled = true
        pendingChunks.removeAll(keepingCapacity: false)
        let active = backend
        backend = nil
        await active?.cancel()
    }

    private func resolveBackend() async throws -> any VoiceDictationSession {
        #if canImport(Speech)
        if #available(macOS 26.0, iOS 26.0, *) {
            let requestedLocale = Locale(identifier: request.locale)
            // Prefer Apple's `DictationTranscriber` for short-form dictation: it is the SpeechAnalyzer module
            // that officially honors `AnalysisContext.contextualStrings` (up to 100 ranked vocabulary hints)
            // AND works across both Apple Silicon and Intel Macs.
            if let dictationLocale = await DictationTranscriber.supportedLocale(equivalentTo: requestedLocale) {
                return AppleDictationAnalyzerSession(request: request, resolvedLocale: dictationLocale)
            }
            if SpeechTranscriber.isAvailable,
               let supportedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) {
                return AppleSpeechAnalyzerSession(request: request, resolvedLocale: supportedLocale)
            }
        }
        return AppleLegacySpeechSession(request: request)
        #else
        throw VoiceError.invalidConfiguration("Apple Speech framework is unavailable on this platform.")
        #endif
    }
}

#if canImport(Speech)

// MARK: - PCM16 Data -> AVAudioPCMBuffer Helper

private enum AppleSpeechPCMBufferBuilder {
    static func makePCM16MonoFormat() -> AVAudioFormat? {
        AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(WAVEncoder.defaultSampleRate),
            channels: 1,
            interleaved: true
        )
    }

    static func makeBuffer(from pcmData: Data, sourceFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frameCount = pcmData.count / MemoryLayout<Int16>.size
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
              ),
              let destPtr = buffer.int16ChannelData?[0] else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        pcmData.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<frameCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1])
                destPtr[i] = Int16(bitPattern: lo | (hi << 8))
            }
        }
        return buffer
    }

    static func convertBuffer(
        _ input: AVAudioPCMBuffer,
        to targetFormat: AVAudioFormat,
        converter: AVAudioConverter
    ) -> AVAudioPCMBuffer? {
        if input.format == targetFormat {
            return input
        }
        let ratio = targetFormat.sampleRate / max(1.0, input.format.sampleRate)
        let capacity = max(64, AVAudioFrameCount(ceil(Double(input.frameLength) * ratio) + 32))
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }
        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, conversionError == nil, output.frameLength > 0 else {
            return nil
        }
        return output
    }

    static func joinSegments(existing: String, next: String) -> String {
        let a = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { return a }
        guard !a.isEmpty else { return b }
        if let last = a.unicodeScalars.last, let first = b.unicodeScalars.first,
           isCJK(last) || isCJK(first) {
            return a + b
        }
        return a + " " + b
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3000...0x303F, 0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }
}

// MARK: - macOS 26+ / iOS 26+ Apple DictationTranscriber Session (Supports AnalysisContext.contextualStrings)

@available(macOS 26.0, iOS 26.0, *)
private actor AppleDictationAnalyzerSession: VoiceDictationSession {
    private let request: VoiceDictationRequest
    private let resolvedLocale: Locale

    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultTask: Task<Void, Never>?
    private var sourceFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?

    private var finalizedText: String = ""
    private var latestVolatileText: String = ""
    private var startedAt: Date?
    private var totalSampleCount: Int = 0
    private var isCancelled = false

    init(request: VoiceDictationRequest, resolvedLocale: Locale) {
        self.request = request
        self.resolvedLocale = resolvedLocale
    }

    func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
        guard !isCancelled else { throw VoiceError.cancelled }

        guard let pcm16Format = AppleSpeechPCMBufferBuilder.makePCM16MonoFormat() else {
            throw VoiceError.invalidConfiguration("Could not create 16 kHz PCM format for Apple DictationTranscriber.")
        }

        let transcriber = DictationTranscriber(
            locale: resolvedLocale,
            preset: .progressiveLongDictation
        )

        if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installRequest.downloadAndInstall()
        }
        guard !isCancelled else { throw VoiceError.cancelled }

        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            throw VoiceError.invalidConfiguration("Apple Dictation on-device model is not installed for \(resolvedLocale.identifier).")
        }

        guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: pcm16Format
        ) else {
            throw VoiceError.invalidConfiguration("No compatible audio format found for Apple DictationTranscriber.")
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])

        // Apple documents up to 100 concise contextual phrases on `DictationTranscriber`.
        let localHints = request.config.cloudApprovedKeywords(mergingContextTerms: request.contextTerms, limit: 100)
        if !localHints.isEmpty {
            let analysisContext = AnalysisContext()
            analysisContext.contextualStrings[.general] = localHints
            try? await analyzer.setContext(analysisContext)
        }

        try await analyzer.prepareToAnalyze(in: bestFormat)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.analyzer = analyzer
        self.inputContinuation = continuation
        self.sourceFormat = pcm16Format
        self.targetFormat = bestFormat
        self.converter = (bestFormat == pcm16Format) ? nil : AVAudioConverter(from: pcm16Format, to: bestFormat)
        self.startedAt = Date()
        self.finalizedText = ""
        self.latestVolatileText = ""
        self.totalSampleCount = 0

        let localeID = resolvedLocale.identifier
        self.resultTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { break }
                    let segment = String(result.text.characters)
                    await self.handleAnalyzerResult(
                        segment: segment,
                        isFinal: result.isFinal,
                        localeID: localeID,
                        onEvent: onEvent
                    )
                }
            } catch {
                // Cancellation or end-of-stream terminates the results loop cleanly.
            }
        }

        try await analyzer.start(inputSequence: stream)
        onEvent(.connected)
    }

    func feedPCM16(_ pcmData: Data) async {
        guard !isCancelled,
              !pcmData.isEmpty,
              let continuation = inputContinuation,
              let sourceFormat,
              let targetFormat else {
            return
        }

        totalSampleCount += pcmData.count / MemoryLayout<Int16>.size

        guard let rawBuffer = AppleSpeechPCMBufferBuilder.makeBuffer(from: pcmData, sourceFormat: sourceFormat) else {
            return
        }

        let readyBuffer: AVAudioPCMBuffer
        if let converter {
            guard let converted = AppleSpeechPCMBufferBuilder.convertBuffer(
                rawBuffer,
                to: targetFormat,
                converter: converter
            ) else {
                return
            }
            readyBuffer = converted
        } else {
            readyBuffer = rawBuffer
        }

        continuation.yield(AnalyzerInput(buffer: readyBuffer))
    }

    func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        guard !isCancelled else { throw VoiceError.cancelled }

        inputContinuation?.finish()
        inputContinuation = nil

        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            self.analyzer = nil
        }

        await resultTask?.value
        resultTask = nil

        let combined = AppleSpeechPCMBufferBuilder.joinSegments(existing: finalizedText, next: latestVolatileText)
        guard !combined.isEmpty else {
            throw VoiceError.emptyTranscript
        }

        let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt ?? Date()) * 1000))
        let duration = audioDurationSeconds > 0
            ? audioDurationSeconds
            : WAVEncoder.durationSeconds(sampleCount: totalSampleCount)

        return VoiceTranscriptionResult(
            text: combined,
            detectedLanguages: [resolvedLocale.identifier],
            latencyMilliseconds: latencyMs,
            providerLabel: "Apple Dictation (On-Device)",
            audioDurationSeconds: duration
        )
    }

    func cancel() async {
        isCancelled = true
        inputContinuation?.finish()
        inputContinuation = nil
        if let analyzer {
            await analyzer.cancelAndFinishNow()
            self.analyzer = nil
        }
        resultTask?.cancel()
        resultTask = nil
    }

    private func handleAnalyzerResult(
        segment: String,
        isFinal: Bool,
        localeID: String,
        onEvent: @Sendable (VoiceStreamEvent) -> Void
    ) {
        guard !isCancelled else { return }
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if isFinal {
            finalizedText = AppleSpeechPCMBufferBuilder.joinSegments(existing: finalizedText, next: trimmed)
            latestVolatileText = ""
            onEvent(.finalized(text: finalizedText, isCumulativeReplacement: true, detectedLanguages: [localeID]))
        } else {
            latestVolatileText = trimmed
            onEvent(.interim(trimmed))
        }
    }
}

// MARK: - macOS 26+ / iOS 26+ Apple SpeechAnalyzer Fallback Session (SpeechTranscriber)

@available(macOS 26.0, iOS 26.0, *)
private actor AppleSpeechAnalyzerSession: VoiceDictationSession {
    private let request: VoiceDictationRequest
    private let resolvedLocale: Locale

    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultTask: Task<Void, Never>?
    private var sourceFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?

    private var finalizedText: String = ""
    private var latestVolatileText: String = ""
    private var startedAt: Date?
    private var totalSampleCount: Int = 0
    private var isCancelled = false

    init(request: VoiceDictationRequest, resolvedLocale: Locale) {
        self.request = request
        self.resolvedLocale = resolvedLocale
    }

    func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
        guard !isCancelled else { throw VoiceError.cancelled }

        guard let pcm16Format = AppleSpeechPCMBufferBuilder.makePCM16MonoFormat() else {
            throw VoiceError.invalidConfiguration("Could not create 16 kHz PCM format for Apple SpeechAnalyzer.")
        }

        let transcriber = SpeechTranscriber(
            locale: resolvedLocale,
            preset: .progressiveTranscription
        )

        if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installRequest.downloadAndInstall()
        }
        guard !isCancelled else { throw VoiceError.cancelled }

        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            throw VoiceError.invalidConfiguration("Apple Speech on-device model is not installed for \(resolvedLocale.identifier).")
        }

        guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: pcm16Format
        ) else {
            throw VoiceError.invalidConfiguration("No compatible audio format found for Apple SpeechAnalyzer.")
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: bestFormat)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.analyzer = analyzer
        self.inputContinuation = continuation
        self.sourceFormat = pcm16Format
        self.targetFormat = bestFormat
        self.converter = (bestFormat == pcm16Format) ? nil : AVAudioConverter(from: pcm16Format, to: bestFormat)
        self.startedAt = Date()
        self.finalizedText = ""
        self.latestVolatileText = ""
        self.totalSampleCount = 0

        let localeID = resolvedLocale.identifier
        self.resultTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { break }
                    let segment = String(result.text.characters)
                    await self.handleAnalyzerResult(
                        segment: segment,
                        isFinal: result.isFinal,
                        localeID: localeID,
                        onEvent: onEvent
                    )
                }
            } catch {
                // Cancellation or end-of-stream terminates the results loop cleanly.
            }
        }

        try await analyzer.start(inputSequence: stream)
        onEvent(.connected)
    }

    func feedPCM16(_ pcmData: Data) async {
        guard !isCancelled,
              !pcmData.isEmpty,
              let continuation = inputContinuation,
              let sourceFormat,
              let targetFormat else {
            return
        }

        totalSampleCount += pcmData.count / MemoryLayout<Int16>.size

        guard let rawBuffer = AppleSpeechPCMBufferBuilder.makeBuffer(from: pcmData, sourceFormat: sourceFormat) else {
            return
        }

        let readyBuffer: AVAudioPCMBuffer
        if let converter {
            guard let converted = AppleSpeechPCMBufferBuilder.convertBuffer(
                rawBuffer,
                to: targetFormat,
                converter: converter
            ) else {
                return
            }
            readyBuffer = converted
        } else {
            readyBuffer = rawBuffer
        }

        continuation.yield(AnalyzerInput(buffer: readyBuffer))
    }

    func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        guard !isCancelled else { throw VoiceError.cancelled }

        inputContinuation?.finish()
        inputContinuation = nil

        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            self.analyzer = nil
        }

        await resultTask?.value
        resultTask = nil

        let combined = Self.combine(finalized: finalizedText, volatile: latestVolatileText)
        guard !combined.isEmpty else {
            throw VoiceError.emptyTranscript
        }

        let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt ?? Date()) * 1000))
        let duration = audioDurationSeconds > 0
            ? audioDurationSeconds
            : WAVEncoder.durationSeconds(sampleCount: totalSampleCount)

        return VoiceTranscriptionResult(
            text: combined,
            detectedLanguages: [resolvedLocale.identifier],
            latencyMilliseconds: latencyMs,
            providerLabel: "Apple SpeechAnalyzer (On-Device)",
            audioDurationSeconds: duration
        )
    }

    func cancel() async {
        isCancelled = true
        inputContinuation?.finish()
        inputContinuation = nil
        if let analyzer {
            await analyzer.cancelAndFinishNow()
            self.analyzer = nil
        }
        resultTask?.cancel()
        resultTask = nil
    }

    private func handleAnalyzerResult(
        segment: String,
        isFinal: Bool,
        localeID: String,
        onEvent: @Sendable (VoiceStreamEvent) -> Void
    ) {
        guard !isCancelled else { return }
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if isFinal {
            finalizedText = Self.joinSegments(existing: finalizedText, next: trimmed)
            latestVolatileText = ""
            onEvent(.finalized(text: finalizedText, isCumulativeReplacement: true, detectedLanguages: [localeID]))
        } else {
            latestVolatileText = trimmed
            onEvent(.interim(trimmed))
        }
    }

    private static func combine(finalized: String, volatile: String) -> String {
        joinSegments(existing: finalized, next: volatile)
    }

    private static func joinSegments(existing: String, next: String) -> String {
        let a = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { return a }
        guard !a.isEmpty else { return b }
        if let last = a.unicodeScalars.last, let first = b.unicodeScalars.first,
           isCJK(last) || isCJK(first) {
            return a + b
        }
        return a + " " + b
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3000...0x303F, 0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }
}

// MARK: - macOS 14–25 / iOS 18–25 SFSpeechRecognizer On-Device Session

private actor AppleLegacySpeechSession: VoiceDictationSession {
    private let request: VoiceDictationRequest

    private var recognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var sourceFormat: AVAudioFormat?

    private var latestTranscript: String = ""
    private var isFinalReceived = false
    private var recognitionError: VoiceError?
    private var finishContinuations: [CheckedContinuation<Void, Error>] = []
    private var startedAt: Date?
    private var totalSampleCount: Int = 0
    private var isCancelled = false

    init(request: VoiceDictationRequest) {
        self.request = request
    }

    func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
        guard !isCancelled else { throw VoiceError.cancelled }

        let authorized = await requestSpeechAuthorization()
        guard !isCancelled else { throw VoiceError.cancelled }
        guard authorized else {
            throw VoiceError.unauthorized("Allow Speech Recognition in System Settings for Apple On-Device mode.")
        }

        let locale = Locale(identifier: request.locale)
        guard let service = SFSpeechRecognizer(locale: locale),
              service.isAvailable,
              service.supportsOnDeviceRecognition else {
            throw VoiceError.invalidConfiguration("Apple On-Device speech is unavailable for \(request.locale). Switch to Google Gemini Live 1 in Voice Settings.")
        }

        guard let pcm16Format = AppleSpeechPCMBufferBuilder.makePCM16MonoFormat() else {
            throw VoiceError.invalidConfiguration("Could not create 16 kHz PCM format for Apple Speech.")
        }

        let audioRequest = SFSpeechAudioBufferRecognitionRequest()
        audioRequest.requiresOnDeviceRecognition = true
        audioRequest.shouldReportPartialResults = true
        audioRequest.taskHint = .dictation
        let localHints = request.config.cloudApprovedKeywords(mergingContextTerms: request.contextTerms, limit: 100)
        if !localHints.isEmpty {
            audioRequest.contextualStrings = localHints
        }

        self.recognizer = service
        self.recognitionRequest = audioRequest
        self.sourceFormat = pcm16Format
        self.startedAt = Date()
        self.latestTranscript = ""
        self.isFinalReceived = false
        self.recognitionError = nil
        self.totalSampleCount = 0

        let localeID = request.locale
        self.recognitionTask = service.recognitionTask(with: audioRequest) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal == true
            let errorMessage = error?.localizedDescription
            Task { [weak self] in
                await self?.handleCallback(
                    transcript: text,
                    isFinal: isFinal,
                    errorMessage: errorMessage,
                    localeID: localeID,
                    onEvent: onEvent
                )
            }
        }

        onEvent(.connected)
    }

    func feedPCM16(_ pcmData: Data) async {
        guard !isCancelled,
              !pcmData.isEmpty,
              let recognitionRequest,
              let sourceFormat,
              let buffer = AppleSpeechPCMBufferBuilder.makeBuffer(from: pcmData, sourceFormat: sourceFormat) else {
            return
        }
        totalSampleCount += pcmData.count / MemoryLayout<Int16>.size
        recognitionRequest.append(buffer)
    }

    func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        guard !isCancelled else { throw VoiceError.cancelled }

        recognitionRequest?.endAudio()

        if !isFinalReceived && recognitionError == nil {
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.handleFinishTimeout()
            }
            defer { timeoutTask.cancel() }

            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if isFinalReceived {
                    continuation.resume()
                } else if let recognitionError {
                    continuation.resume(throwing: recognitionError)
                } else if isCancelled {
                    continuation.resume(throwing: VoiceError.cancelled)
                } else {
                    finishContinuations.append(continuation)
                }
            }
        }

        cleanup()

        let finalText = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.isEmpty else {
            throw VoiceError.emptyTranscript
        }

        let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt ?? Date()) * 1000))
        let duration = audioDurationSeconds > 0
            ? audioDurationSeconds
            : WAVEncoder.durationSeconds(sampleCount: totalSampleCount)

        return VoiceTranscriptionResult(
            text: finalText,
            detectedLanguages: [request.locale],
            latencyMilliseconds: latencyMs,
            providerLabel: "Apple On-Device (Offline)",
            audioDurationSeconds: duration
        )
    }

    func cancel() async {
        isCancelled = true
        resumeAll(throwing: .cancelled)
        cleanup()
    }

    private func handleCallback(
        transcript: String?,
        isFinal: Bool,
        errorMessage: String?,
        localeID: String,
        onEvent: @Sendable (VoiceStreamEvent) -> Void
    ) {
        guard !isCancelled else { return }

        if let transcript, !transcript.isEmpty {
            latestTranscript = transcript
            if isFinal {
                onEvent(.finalized(text: transcript, isCumulativeReplacement: true, detectedLanguages: [localeID]))
            } else {
                onEvent(.interim(transcript))
            }
        }

        if isFinal {
            isFinalReceived = true
            onEvent(.turnComplete)
            resumeAllSuccess()
        } else if let errorMessage {
            if !latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isFinalReceived = true
                resumeAllSuccess()
            } else {
                let err = VoiceError.invalidResponse(errorMessage)
                recognitionError = err
                resumeAll(throwing: err)
            }
        }
    }

    private func handleFinishTimeout() {
        guard !isFinalReceived, !isCancelled else { return }
        if !latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            isFinalReceived = true
            resumeAllSuccess()
        } else {
            let err = VoiceError.emptyTranscript
            recognitionError = err
            resumeAll(throwing: err)
        }
    }

    private func resumeAllSuccess() {
        let waiting = finishContinuations
        finishContinuations.removeAll()
        for cont in waiting {
            cont.resume()
        }
    }

    private func resumeAll(throwing error: VoiceError) {
        let waiting = finishContinuations
        finishContinuations.removeAll()
        for cont in waiting {
            cont.resume(throwing: error)
        }
    }

    private func cleanup() {
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        recognizer = nil
    }

    private func requestSpeechAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}

#endif
