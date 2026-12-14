import AVFoundation
import SwiftUI

struct VoiceDraftView: View {
    @StateObject private var recorder = VoiceRecorder()
    @Environment(\.scenePhase) private var scene
    @State private var language = "en-US"
    @State private var shared: VoiceDraft?
    @FocusState private var editing: Bool
    private let store = VoiceDraftStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Spoken language", selection: $language) {
                        Text("English").tag("en-US")
                        Text("普通话").tag("zh-CN")
                    }
                    .disabled(recorder.phase != .idle)
                    if recorder.phase == .idle {
                        Button("Record", systemImage: "mic.fill") {
                            editing = false
                            recorder.start(locale: language)
                        }
                    } else {
                        if recorder.phase == .recording {
                            Button("Stop recording", systemImage: "stop.circle.fill") { recorder.stop() }
                                .tint(.red)
                        } else {
                            ProgressView(recorder.phase == .authorizing ? "Checking permissions" : "Finishing")
                        }
                        Button("Cancel", role: .cancel) { recorder.cancel() }
                    }
                } footer: {
                    Text("On-device dictation, up to 60 seconds. Recording stops when you leave the app.")
                }
                Section {
                    TextEditor(text: $recorder.text)
                        .frame(minHeight: 100)
                        .focused($editing)
                        .accessibilityLabel("Voice draft")
                        .disabled(recorder.phase != .idle)
                    Button("Share with keyboard for 30 seconds", systemImage: "keyboard") {
                        editing = false
                        do {
                            shared = try store.publish(recorder.text)
                            recorder.message = "Return to your app. In SmallDiff, tap Voice draft, then Insert at Cursor."
                        } catch {
                            recorder.message = "Cannot share this draft. Try a shorter draft or use Copy."
                        }
                    }
                    .disabled(empty)
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = recorder.text
                        recorder.message = "Copied."
                    }
                    .disabled(empty)
                    if shared != nil {
                        Button("Withdraw shared draft", role: .destructive) { withdraw() }
                    }
                    Button("Clear", role: .destructive) {
                        withdraw()
                        recorder.text = ""
                    }
                } header: {
                    Text("Review before sharing")
                } footer: {
                    Text("Sharing sends only this text to your SmallDiff keyboard. Insertion requires Allow Full Access. You can always copy the text instead.")
                }
                .disabled(recorder.phase != .idle)
                if let message = recorder.message { Text(message).font(.callout) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("SayKey")
            .onAppear { shared = store.pending() }
            .onDisappear { recorder.cancel() }
            .task(id: shared?.id) {
                guard let draft = shared else { return }
                try? await Task.sleep(for: .seconds(max(0, draft.expires.timeIntervalSinceNow)))
                if !Task.isCancelled, shared?.id == draft.id {
                    shared = store.pending()
                    recorder.message = nil
                }
            }
            .onChange(of: scene) { _, phase in
                if phase == .active {
                    shared = store.pending()
                    if shared == nil { recorder.message = nil }
                } else if phase == .background || recorder.phase == .recording || recorder.phase == .finishing {
                    recorder.cancel()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
                recorder.cancel("Recording interrupted.")
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
                if let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    recorder.cancel("Audio device disconnected.")
                }
            }
        }
    }

    private var empty: Bool { recorder.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func withdraw() {
        if let shared, !store.take(shared), store.pending() == shared {
            recorder.message = "Could not withdraw. Try again."
            return
        }
        shared = nil
        recorder.message = nil
    }
}
