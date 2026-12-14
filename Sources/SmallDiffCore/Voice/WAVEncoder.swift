import Foundation

/// Pure-Swift RIFF/WAVE encoder for 16 kHz mono 16-bit signed linear PCM audio.
/// Keeps uploads lightweight (~32 KB/s, so a 10s utterance is ~320 KB) for sub-second cloud transcription.
public enum WAVEncoder {
    public static let defaultSampleRate: Int = 16_000
    public static let headerByteCount: Int = 44

    public static func encodePCM16Mono(samples: [Int16], sampleRate: Int = defaultSampleRate) -> Data {
        let safeSampleRate = max(8_000, sampleRate)
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(safeSampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * MemoryLayout<Int16>.size)
        let riffChunkSize = UInt32(36) &+ dataSize

        var data = Data()
        data.reserveCapacity(headerByteCount + Int(dataSize))

        // RIFF header
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLittleEndian(riffChunkSize, to: &data)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"

        // fmt subchunk
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLittleEndian(UInt32(16), to: &data)          // PCM subchunk size
        appendLittleEndian(UInt16(1), to: &data)           // PCM audio format
        appendLittleEndian(channels, to: &data)
        appendLittleEndian(UInt32(safeSampleRate), to: &data)
        appendLittleEndian(byteRate, to: &data)
        appendLittleEndian(blockAlign, to: &data)
        appendLittleEndian(bitsPerSample, to: &data)

        // data subchunk
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLittleEndian(dataSize, to: &data)

        for sample in samples {
            appendLittleEndian(sample, to: &data)
        }

        return data
    }

    public static func durationSeconds(sampleCount: Int, sampleRate: Int = defaultSampleRate) -> Double {
        guard sampleRate > 0 else { return 0 }
        return Double(sampleCount) / Double(sampleRate)
    }

    public static func durationSeconds(wavData: Data, sampleRate: Int = defaultSampleRate) -> Double {
        guard wavData.count > headerByteCount, sampleRate > 0 else { return 0 }
        let sampleCount = (wavData.count - headerByteCount) / MemoryLayout<Int16>.size
        return Double(sampleCount) / Double(sampleRate)
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes in
            data.append(contentsOf: bytes)
        }
    }
}

/// Local energy gate preventing pure silence or sub-quarter-second accidental taps
/// from being sent to cloud ASR endpoints (eliminates Whisper/ASR silence hallucinations per SayKey PRD §6).
public enum VoiceAudioGate {
    public struct Assessment: Equatable, Sendable {
        public let durationSeconds: Double
        public let rmsLevel: Float
        public let peakLevel: Float
        public let activeFrameRatio: Float
        public let hasSpeech: Bool

        public init(
            durationSeconds: Double,
            rmsLevel: Float,
            peakLevel: Float,
            activeFrameRatio: Float,
            hasSpeech: Bool
        ) {
            self.durationSeconds = durationSeconds
            self.rmsLevel = rmsLevel
            self.peakLevel = peakLevel
            self.activeFrameRatio = activeFrameRatio
            self.hasSpeech = hasSpeech
        }
    }

    public static let minimumDurationSeconds: Double = 0.25
    public static let minimumRMSForSpeech: Float = 0.004
    public static let minimumPeakForSpeech: Float = 0.020
    public static let frameEnergyThreshold: Float = 0.006

    public static func normalizedRMS(samples: [Int16]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSquares: Double = 0
        for sample in samples {
            let normalized = Double(sample) / 32768.0
            sumSquares += normalized * normalized
        }
        return Float(sqrt(sumSquares / Double(samples.count)))
    }

    public static func assess(samples: [Int16], sampleRate: Int = WAVEncoder.defaultSampleRate) -> Assessment {
        guard !samples.isEmpty, sampleRate > 0 else {
            return Assessment(durationSeconds: 0, rmsLevel: 0, peakLevel: 0, activeFrameRatio: 0, hasSpeech: false)
        }

        let duration = WAVEncoder.durationSeconds(sampleCount: samples.count, sampleRate: sampleRate)
        var sumSquares: Double = 0
        var peak: Float = 0
        for sample in samples {
            let normalized = Float(sample) / 32768.0
            let magnitude = abs(normalized)
            if magnitude > peak { peak = magnitude }
            sumSquares += Double(normalized * normalized)
        }
        let rms = Float(sqrt(sumSquares / Double(samples.count)))

        let frameSize = max(1, sampleRate / 50) // 20 ms frames
        let frameCount = max(1, (samples.count + frameSize - 1) / frameSize)
        var activeFrames = 0
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + frameSize)
            var frameSum: Double = 0
            for i in index..<end {
                let normalized = Double(samples[i]) / 32768.0
                frameSum += normalized * normalized
            }
            let frameRMS = Float(sqrt(frameSum / Double(end - index)))
            if frameRMS >= frameEnergyThreshold {
                activeFrames += 1
            }
            index = end
        }
        let activeRatio = Float(activeFrames) / Float(frameCount)

        let hasSpeech = duration >= minimumDurationSeconds
            && (rms >= minimumRMSForSpeech || (peak >= minimumPeakForSpeech && activeRatio >= 0.03))

        return Assessment(
            durationSeconds: duration,
            rmsLevel: rms,
            peakLevel: peak,
            activeFrameRatio: activeRatio,
            hasSpeech: hasSpeech
        )
    }

    public static func validateForCloudUpload(samples: [Int16], sampleRate: Int = WAVEncoder.defaultSampleRate) throws -> Assessment {
        guard !samples.isEmpty else {
            throw VoiceError.emptyAudio
        }
        let assessment = assess(samples: samples, sampleRate: sampleRate)
        if assessment.durationSeconds < minimumDurationSeconds {
            throw VoiceError.audioTooShort
        }
        if !assessment.hasSpeech {
            throw VoiceError.silenceOnly
        }
        return assessment
    }
}
