import Foundation

/// Shared 16 kHz mono signed PCM16 streaming format constants.
public enum VoiceAudioFormat {
    public static let sampleRate: Int = 16_000

    public static func durationSeconds(sampleCount: Int, sampleRate: Int = Self.sampleRate) -> Double {
        guard sampleRate > 0 else { return 0 }
        return Double(sampleCount) / Double(sampleRate)
    }
}

/// Local energy gate preventing pure silence or sub-quarter-second accidental taps
/// from finalizing cloud ASR turns.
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

    public static func assess(samples: [Int16], sampleRate: Int = VoiceAudioFormat.sampleRate) -> Assessment {
        guard !samples.isEmpty, sampleRate > 0 else {
            return Assessment(durationSeconds: 0, rmsLevel: 0, peakLevel: 0, activeFrameRatio: 0, hasSpeech: false)
        }

        let duration = VoiceAudioFormat.durationSeconds(sampleCount: samples.count, sampleRate: sampleRate)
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

    public static func validateForCloudUpload(samples: [Int16], sampleRate: Int = VoiceAudioFormat.sampleRate) throws -> Assessment {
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
