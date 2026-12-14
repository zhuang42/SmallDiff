import Foundation

/// Input parameters for launching a single Voice Dictation turn across any backend
/// (Google Gemini Transcribe Live 1, Apple On-Device SpeechAnalyzer/SFSpeechRecognizer, or future engines).
public struct VoiceDictationRequest: Equatable, Sendable {
    public let config: VoiceServiceConfig
    public let apiKey: String?
    public let sourceText: String?
    public let contextTerms: [String]
    public let locale: String

    public init(
        config: VoiceServiceConfig,
        apiKey: String? = nil,
        sourceText: String? = nil,
        contextTerms: [String] = [],
        locale: String = "zh-CN"
    ) {
        self.config = config
        self.apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceText = sourceText
        self.contextTerms = contextTerms
        self.locale = locale
    }
}

/// Minimal unified lifecycle for all Voice Dictation engines:
/// `start(onEvent:)` -> stream 16 kHz mono PCM16 chunks via `feedPCM16(_:)` -> `finish(...)` or `cancel()`.
///
/// Design principle: ZERO hidden cross-engine fallbacks. Each concrete session owns its exact transport
/// and surfaces real errors transparently so callers can retry or switch engines explicitly.
public protocol VoiceDictationSession: Sendable {
    func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws
    func feedPCM16(_ pcmData: Data) async
    func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult
    func cancel() async
}

/// Factory creating engine-specific `VoiceDictationSession` instances without leaking provider details to UI/recorders.
public protocol VoiceDictationProvider: Sendable {
    func makeSession(request: VoiceDictationRequest) throws -> any VoiceDictationSession
    func testConnection(config: VoiceServiceConfig, apiKey: String?) async throws -> ConnectionTestResult
}

// MARK: - PCM16 Shared Helpers

public enum VoicePCM16Codec {
    /// Encodes 16-bit signed mono PCM samples into little-endian bytes (`audio/pcm;rate=16000`).
    public static func encodeLittleEndian(_ samples: [Int16]) -> Data {
        var data = Data()
        data.reserveCapacity(samples.count * MemoryLayout<Int16>.size)
        for sample in samples {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Decodes little-endian 16-bit signed PCM bytes into `Int16` samples.
    public static func decodeLittleEndian(_ data: Data) -> [Int16] {
        let count = data.count / MemoryLayout<Int16>.size
        guard count > 0 else { return [] }
        var samples = [Int16](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1])
                samples[i] = Int16(bitPattern: lo | (hi << 8))
            }
        }
        return samples
    }
}

// MARK: - Google Gemini Transcribe Live 1 Session (Exact Antigravity Dictation Engine, Zero Hidden Fallback)

/// Real-time WebSocket dictation session powered by `gemini-transcribe-live-1`.
/// Buffers opening 16 kHz PCM16 frames during handshake, validates audio energy locally on finish,
/// and returns the finalized transcript directly without silently falling back to a separate batch HTTP endpoint.
public actor GeminiLiveDictationSession: VoiceDictationSession {
    private let request: VoiceDictationRequest
    private let maxBufferedSamples: Int

    private var liveSession: GeminiLiveTranscribeSession?
    private var pendingEarlyChunks: [Data] = []
    private var capturedSamples: [Int16] = []
    private var startError: VoiceError?
    private var isCancelled = false

    public init(request: VoiceDictationRequest, maxDurationSeconds: Int = 600) {
        self.request = request
        self.maxBufferedSamples = max(1, maxDurationSeconds) * WAVEncoder.defaultSampleRate
    }

    public func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
        guard !isCancelled else { throw VoiceError.cancelled }

        let session = GeminiLiveTranscribeSession(
            config: request.config,
            apiKey: request.apiKey,
            sourceText: request.sourceText,
            contextTerms: request.contextTerms,
            onEvent: onEvent
        )
        self.liveSession = session

        do {
            try await session.startConnection()
        } catch let error as VoiceError {
            self.startError = error
            self.liveSession = nil
            throw error
        } catch {
            let mapped = VoiceError.webSocketError(error.localizedDescription)
            self.startError = mapped
            self.liveSession = nil
            throw mapped
        }

        if !pendingEarlyChunks.isEmpty {
            let early = pendingEarlyChunks
            pendingEarlyChunks.removeAll()
            for chunk in early {
                await session.sendPCM16Chunk(chunk)
            }
        }
    }

    public func feedPCM16(_ pcmData: Data) async {
        guard !isCancelled, !pcmData.isEmpty else { return }

        let decoded = VoicePCM16Codec.decodeLittleEndian(pcmData)
        let remaining = maxBufferedSamples - capturedSamples.count
        if remaining > 0 {
            capturedSamples.append(contentsOf: decoded.prefix(remaining))
        }

        if let liveSession {
            await liveSession.sendPCM16Chunk(pcmData)
        } else if startError == nil {
            pendingEarlyChunks.append(pcmData)
        }
    }

    public func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        guard !isCancelled else { throw VoiceError.cancelled }

        let samples = capturedSamples
        capturedSamples.removeAll(keepingCapacity: false)
        pendingEarlyChunks.removeAll(keepingCapacity: false)

        if let startError {
            throw startError
        }

        // Local audio energy & duration gate eliminates empty/silent turns before waiting on the server.
        do {
            _ = try VoiceAudioGate.validateForCloudUpload(samples: samples)
        } catch {
            await liveSession?.cancel()
            liveSession = nil
            throw error
        }

        guard let liveSession else {
            throw VoiceError.webSocketError("Gemini Live session was not started.")
        }
        self.liveSession = nil

        let measuredDuration = audioDurationSeconds > 0
            ? audioDurationSeconds
            : WAVEncoder.durationSeconds(sampleCount: samples.count)
        return try await liveSession.finishTurn(audioDurationSeconds: measuredDuration)
    }

    public func cancel() async {
        isCancelled = true
        capturedSamples.removeAll(keepingCapacity: false)
        pendingEarlyChunks.removeAll(keepingCapacity: false)
        let session = liveSession
        liveSession = nil
        await session?.cancel()
    }
}

// MARK: - Batch Cloud Dictation Session (Backwards-Compatible Adapter for Non-Streaming Cloud Engines)

/// RAM-only batch cloud session wrapping `VoiceTranscriptionClient` (`gemini-transcribe-1`, OpenAI, Groq, local Whisper)
/// so existing saved configurations continue to work seamlessly through the exact same `VoiceDictationSession` protocol.
public actor BatchCloudDictationSession: VoiceDictationSession {
    private let request: VoiceDictationRequest
    private let cloudClient: any VoiceTranscriptionClient
    private let maxBufferedSamples: Int

    private var samples: [Int16] = []
    private var isCancelled = false

    public init(
        request: VoiceDictationRequest,
        cloudClient: any VoiceTranscriptionClient = CloudVoiceClient(),
        maxDurationSeconds: Int = 120
    ) {
        self.request = request
        self.cloudClient = cloudClient
        self.maxBufferedSamples = max(1, maxDurationSeconds) * WAVEncoder.defaultSampleRate
    }

    public func start(onEvent: @escaping @Sendable (VoiceStreamEvent) -> Void) async throws {
        guard !isCancelled else { throw VoiceError.cancelled }
        let baseURL = try request.config.validatedURL()
        if EndpointTrust.classify(url: baseURL) == .external && (request.apiKey?.isEmpty ?? true) {
            throw VoiceError.missingAPIKey(request.config.engine.displayName)
        }
        onEvent(.connected)
    }

    public func feedPCM16(_ pcmData: Data) async {
        guard !isCancelled, !pcmData.isEmpty else { return }
        let decoded = VoicePCM16Codec.decodeLittleEndian(pcmData)
        let remaining = maxBufferedSamples - samples.count
        if remaining > 0 {
            samples.append(contentsOf: decoded.prefix(remaining))
        }
    }

    public func finish(audioDurationSeconds: Double) async throws -> VoiceTranscriptionResult {
        guard !isCancelled else { throw VoiceError.cancelled }
        let captured = samples
        samples.removeAll(keepingCapacity: false)

        let assessment = try VoiceAudioGate.validateForCloudUpload(samples: captured)
        let wavData = WAVEncoder.encodePCM16Mono(samples: captured)
        let duration = audioDurationSeconds > 0 ? audioDurationSeconds : assessment.durationSeconds

        return try await cloudClient.transcribe(
            audioWAVData: wavData,
            audioDurationSeconds: duration,
            config: request.config,
            apiKey: request.apiKey,
            sourceText: request.sourceText,
            contextTerms: request.contextTerms
        )
    }

    public func cancel() async {
        isCancelled = true
        samples.removeAll(keepingCapacity: false)
    }
}

// MARK: - Default Provider

public final class DefaultVoiceDictationProvider: VoiceDictationProvider, Sendable {
    public typealias OnDeviceSessionFactory = @Sendable (VoiceDictationRequest) throws -> any VoiceDictationSession

    private let cloudClient: any VoiceTranscriptionClient
    private let onDeviceSessionFactory: OnDeviceSessionFactory?

    public init(
        cloudClient: any VoiceTranscriptionClient = CloudVoiceClient(),
        onDeviceSessionFactory: OnDeviceSessionFactory? = nil
    ) {
        self.cloudClient = cloudClient
        self.onDeviceSessionFactory = onDeviceSessionFactory
    }

    public func makeSession(request: VoiceDictationRequest) throws -> any VoiceDictationSession {
        switch request.config.engine {
        case .geminiLive:
            return GeminiLiveDictationSession(request: request)
        case .geminiTranscribe, .openAITranscribe, .openAICompatibleASR:
            return BatchCloudDictationSession(request: request, cloudClient: cloudClient)
        case .appleOnDevice:
            guard let onDeviceSessionFactory else {
                throw VoiceError.invalidConfiguration("Apple On-Device speech requires macOS or iOS.")
            }
            return try onDeviceSessionFactory(request)
        }
    }

    public func testConnection(
        config: VoiceServiceConfig,
        apiKey: String?
    ) async throws -> ConnectionTestResult {
        try await cloudClient.testVoiceConnection(config: config, apiKey: apiKey)
    }
}
