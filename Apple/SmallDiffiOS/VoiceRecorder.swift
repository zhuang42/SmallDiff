import AVFoundation
import Speech
import SwiftUI

/// The audio tap runs on an audio thread. Do not inherit a MainActor closure here.
private func attachAudio(_ node: AVAudioInputNode, request: SFSpeechAudioBufferRecognitionRequest) {
    node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
        request.append(buffer)
    }
}

@MainActor
final class VoiceRecorder: ObservableObject {
    enum Phase { case idle, authorizing, recording, finishing }
    @Published private(set) var phase: Phase = .idle
    @Published var text = ""
    @Published var message: String?
    private var token: UUID?
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var original = ""

    func start(locale: String) {
        guard phase == .idle else { return }
        let id = UUID()
        token = id
        phase = .authorizing
        original = text
        message = nil
        Task {
            let allowed = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
            guard token == id else { return }
            guard allowed else { return cancel("Allow speech recognition in Settings to dictate.") }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard token == id else { return }
            guard granted else { return cancel("Allow microphone access in Settings to dictate.") }
            guard UIApplication.shared.applicationState == .active else {
                return cancel("Tap Record again when the app is active.")
            }
            begin(id, locale: locale)
        }
    }

    private func begin(_ id: UUID, locale: String) {
        guard let service = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              service.isAvailable, service.supportsOnDeviceRecognition else {
            return cancel("On-device speech is unavailable for this language. Try another language or type below.")
        }
        let audio = AVAudioSession.sharedInstance()
        let input = AVAudioEngine()
        do {
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            let node = input.inputNode
            let format = node.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                try? audio.setActive(false, options: .notifyOthersOnDeactivation)
                return cancel("No microphone is available.")
            }
            let stream = SFSpeechAudioBufferRecognitionRequest()
            stream.requiresOnDeviceRecognition = true
            stream.shouldReportPartialResults = true
            stream.taskHint = .dictation
            engine = input
            recognizer = service
            request = stream
            attachAudio(node, request: stream)
            phase = .recording
            recognition = service.recognitionTask(with: stream) { [weak self] result, error in
                let transcript = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self, self.token == id else { return }
                    if let transcript, !transcript.isEmpty {
                        self.text = self.original.isEmpty ? transcript : self.original + " " + transcript
                    }
                    if final {
                        self.reset()
                    } else if failed {
                        self.cancel("Could not finish dictation. Try again.")
                    }
                }
            }
            input.prepare()
            try input.start()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled, self?.token == id { self?.stop() }
            }
        } catch {
            cancel("Could not start recording. Check the microphone and try again.")
        }
    }

    func stop() {
        guard phase == .recording, let id = token else { return }
        phase = .finishing
        stopAudio()
        request?.endAudio()
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, self?.token == id {
                self?.cancel("No final transcript. Try again.")
            }
        }
    }

    func cancel(_ reason: String? = nil) {
        guard phase != .idle else { return }
        text = original
        message = reason
        reset()
    }

    private func stopAudio() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func reset() {
        token = nil
        timeout?.cancel()
        timeout = nil
        stopAudio()
        recognition?.cancel()
        recognition = nil
        request = nil
        recognizer = nil
        original = ""
        phase = .idle
    }
}
