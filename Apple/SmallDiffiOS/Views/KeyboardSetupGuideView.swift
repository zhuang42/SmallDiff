import SwiftUI
import UIKit

struct KeyboardSetupGuideView: View {
    @State private var practiceText = "Please help me review this PR when you are convenient.\nI’ll probally miss standup today.\nI might need another day."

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
                            Text("SmallDiff Keyboard")
                                .font(.headline)
                            Text("Inline English refinement with Minimal and Native styles inside Notes, Messages, and any app supporting custom keyboards.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Enable SmallDiff Keyboard") {
                    stepRow(
                        number: 1,
                        title: "Add the Keyboard",
                        detail: "Open Settings → General → Keyboard → Keyboards → Add New Keyboard… → SmallDiff."
                    )
                    stepRow(
                        number: 2,
                        title: "Allow Full Access (for Refine)",
                        detail: "Tap SmallDiff in Keyboards and turn on Allow Full Access so the keyboard can reach your configured model. Without Full Access, basic English typing, Delete, and Globe switching still work."
                    )
                    stepRow(
                        number: 3,
                        title: "Select & Refine in Notes or Messages",
                        detail: "Type with your usual keyboard, select English text, long-press the Globe key to switch to SmallDiff, then tap Refine to preview, inspect Diff, and confirm Replace."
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
                    Text("Select a sentence below and switch to the SmallDiff keyboard using the Globe key:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $practiceText)
                        .frame(minHeight: 110)
                        .font(.body)
                }

                Section("Privacy") {
                    Label("Only selected text is sent after you tap Refine.", systemImage: "hand.raised")
                    Label("Refine saves no text. Shared SayKey drafts are available locally for 30 seconds.", systemImage: "trash.slash")
                    Label("Password fields are never processed.", systemImage: "lock.shield")
                }
                .font(.footnote)
            }
            .navigationTitle("SmallDiff")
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
