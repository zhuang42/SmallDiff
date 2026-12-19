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
                        title: "Arm Mic Once, Speak Directly Inside Any App",
                        detail: "Switch to SmallDiff with the Globe key. Tap Enable SayKey Mic once, return with ◀ Back, and dictate right inside the keyboard with live captions and 1-tap Undo — no app switching for 5 minutes."
                    )
                    stepRow(
                        number: 4,
                        title: "Select English to Refine or Voice Edit",
                        detail: "Highlight any English sentence to tap Refine for inline word diffs, or speak a voice edit while text is selected."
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
                    Text("Switch to the SmallDiff keyboard with the Globe key to test instant Voice Pad or select the English line and tap Refine:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $practiceText)
                        .frame(minHeight: 110)
                        .font(.body)
                }

                Section("Privacy") {
                    Label("Audio stays in RAM only and is discarded right after transcription.", systemImage: "memorychip")
                    Label("Background keyboard mic automatically pauses after 5 minutes of inactivity, and delivered transcripts are cleared immediately on ACK.", systemImage: "timer")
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
