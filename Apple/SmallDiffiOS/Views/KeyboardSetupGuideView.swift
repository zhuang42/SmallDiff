import SwiftUI
import UIKit

struct KeyboardSetupGuideView: View {
    @State private var practiceText = "跟蓝舟说一下，QuickNote 的 iOS keyboard 先不要 merge。\nPlease help me review this PR when you are convenient."

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image("BrandIcon")
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 56, height: 56)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("SmallDiff + SayKey")
                                .font(.headline)
                            Text("Voice-first Chinese + English mixed keyboard powered by cloud speech models, plus 1-tap inline English refinement.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Enable Voice-First Keyboard") {
                    stepRow(
                        number: 1,
                        title: "Add the SmallDiff Keyboard",
                        detail: "Open Settings → General → Keyboard → Keyboards → Add New Keyboard… → SmallDiff."
                    )
                    stepRow(
                        number: 2,
                        title: "Turn On Allow Full Access",
                        detail: "Tap SmallDiff in Keyboards and enable Allow Full Access for Cloud Voice handoff and inline Refine. Offline English QWERTY always works even with Full Access off."
                    )
                    stepRow(
                        number: 3,
                        title: "Speak Mixed ZH+EN or Select to Refine",
                        detail: "Switch to SmallDiff with the Globe key. Tap the big Speak button to dictate Chinese + English together, then tap Insert at Cursor. Select English text anytime to tap Refine."
                    )
                    stepRow(
                        number: 4,
                        title: "Optional: Bind iPhone Action Button",
                        detail: "In Settings → Action Button → Shortcut, choose “SayKey Voice” for instant 1-press dictation from any app."
                    )

                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "gear")
                            Text("Open iOS Settings")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Section("Try It Here") {
                    Text("Switch to the SmallDiff keyboard with the Globe key to test Voice Pad or select the English line and tap Refine:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $practiceText)
                        .frame(minHeight: 110)
                        .font(.body)
                }

                Section("Privacy") {
                    Label("Audio stays in RAM only and is discarded right after transcription.", systemImage: "memorychip")
                    Label("Shared SayKey drafts expire locally after 90 seconds and insert only once.", systemImage: "timer")
                    Label("Only selected text is sent after you tap Refine. Password fields are never processed.", systemImage: "lock.shield")
                }
                .font(.footnote)
            }
            .navigationTitle("Setup")
        }
    }

    private func stepRow(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.caption.bold())
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.15), in: Circle())
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
