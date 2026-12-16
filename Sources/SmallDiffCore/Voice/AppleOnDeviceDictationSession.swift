#if canImport(Speech) && canImport(AVFoundation)
@preconcurrency import AVFoundation
import Foundation
import Speech

/// Shared Apple On-Device `VoiceDictationSession` for macOS 26+ and iOS 26+.
///
/// Uses Apple's latest `SpeechAnalyzer` + `DictationTranscriber` with `AnalysisContext.contextualStrings`
/// (up to 100 context-ranked adaptive vocabulary terms, 100% offline on-device, zero legacy `SFSpeechRecognizer`
/// or `SpeechTranscriber` fallback paths).
///
/// Consumes the exact same 16 kHz mono little-endian PCM16 chunks as `GeminiLiveDictationSession`,
/// keeping macOS, iOS, and `SmallDiffEval` on a single production implementation.
@available(macOS 26.0, iOS 26.0, *)
public actor AppleOnDeviceDictationSession: VoiceDictationSession {
    private let request: VoiceDictationRequest

    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultTask: Task<Void, Never>?
    private var sourceFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var resolvedLocaleID: String

    private var finalizedText: String = ""
    private var latestVolatileText: String = ""
    private var startedAt: Date?
    private var totalSampleCount: Int = 0
    private var isCancelled = false

    public init(request: VoiceDictationRequest) {
        self.request = request
        self.resolvedLocaleID = request.locale
    }

    public static func makeProvider(
        connectionTester: any VoiceConnectionTester = GeminiVoiceConnectionTester()
    ) -> DefaultVoiceDictationProvider {
        DefaultVoiceDictationProvider(
            connectionTester: connectionTester,
            onDeviceSessionFactory: { request in
                AppleOnDeviceDictationSession(request: request)
            }
        )
    }

    public func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
        guard !isCancelled else { throw VoiceError.cancelled }

        let requestedLocale = Locale(identifier: request.locale)
        guard let supportedLocale = await DictationTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
            throw VoiceError.invalidConfiguration(
                "Apple SpeechAnalyzer on-device dictation is unavailable for \(request.locale)."
            )
        }
        guard !isCancelled else { throw VoiceError.cancelled }

        guard let pcm16Format = Self.makePCM16MonoFormat() else {
            throw VoiceError.invalidConfiguration("Could not create 16 kHz PCM format for Apple SpeechAnalyzer.")
        }

        let transcriber = DictationTranscriber(
            locale: supportedLocale,
            preset: .progressiveLongDictation
        )

        if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installRequest.downloadAndInstall()
        }
        guard !isCancelled else { throw VoiceError.cancelled }

        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            throw VoiceError.invalidConfiguration(
                "Apple SpeechAnalyzer on-device model is not installed for \(supportedLocale.identifier)."
            )
        }

        guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: pcm16Format
        ) else {
            throw VoiceError.invalidConfiguration("No compatible audio format found for Apple SpeechAnalyzer.")
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])

        // Apple `DictationTranscriber` accepts up to 100 phrases via `AnalysisContext`, though
        // real-audio ablation proved `K<=10` unpadded high-precision hints (from `VoiceConfigManager`)
        // maximize recall and minimize FST latency without the `K=30..100` dilution cliff.
        let localHints = VoiceServiceConfig.sanitizedVocabularyHints(request.contextTerms, limit: 100)
        if !localHints.isEmpty {
            let analysisContext = AnalysisContext()
            analysisContext.contextualStrings[.general] = localHints
            try await analyzer.setContext(analysisContext)
        }

        try await analyzer.prepareToAnalyze(in: bestFormat)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let localeID = supportedLocale.identifier
        self.analyzer = analyzer
        self.inputContinuation = continuation
        self.sourceFormat = pcm16Format
        self.targetFormat = bestFormat
        self.converter = (bestFormat == pcm16Format) ? nil : AVAudioConverter(from: pcm16Format, to: bestFormat)
        self.resolvedLocaleID = localeID
        self.startedAt = Date()
        self.finalizedText = ""
        self.latestVolatileText = ""
        self.totalSampleCount = 0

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

    public func feedPCM16(_ pcmData: Data) async {
        guard !isCancelled,
              !pcmData.isEmpty,
              let continuation = inputContinuation,
              let sourceFormat,
              let targetFormat else {
            return
        }

        totalSampleCount += pcmData.count / MemoryLayout<Int16>.size

        guard let rawBuffer = Self.makeBuffer(from: pcmData, sourceFormat: sourceFormat) else {
            return
        }

        let readyBuffer: AVAudioPCMBuffer
        if let converter {
            guard let converted = Self.convertBuffer(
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

    public func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        guard !isCancelled else { throw VoiceError.cancelled }

        inputContinuation?.finish()
        inputContinuation = nil

        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            self.analyzer = nil
        }

        await resultTask?.value
        resultTask = nil

        let combined = Self.joinSegments(existing: finalizedText, next: latestVolatileText)
        guard !combined.isEmpty else {
            throw VoiceError.emptyTranscript
        }

        let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt ?? Date()) * 1000))
        let duration = audioDurationSeconds > 0
            ? audioDurationSeconds
            : VoiceAudioFormat.durationSeconds(sampleCount: totalSampleCount)

        return VoiceTranscriptionResult(
            text: combined,
            detectedLanguages: [resolvedLocaleID],
            latencyMilliseconds: latencyMs,
            providerLabel: "Apple SpeechAnalyzer (On-Device)",
            audioDurationSeconds: duration
        )
    }

    public func cancel() async {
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

    // MARK: - Result Assembly & PCM16 Conversion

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

    private static func makePCM16MonoFormat() -> AVAudioFormat? {
        AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(VoiceAudioFormat.sampleRate),
            channels: 1,
            interleaved: true
        )
    }

    private static func makeBuffer(from pcmData: Data, sourceFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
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

    private static func convertBuffer(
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
#endif
