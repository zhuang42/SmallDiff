import SwiftUI

struct MacOnboardingView: View {
    @Binding var isAccessibilityTrusted: Bool
    let onRefreshTrust: () -> Void
    let onFinish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to SmallDiff")
                        .font(.title2.bold())
                    Text("Minimal inline English refinement for macOS")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Label(
                    isAccessibilityTrusted ? "Accessibility access granted" : "Accessibility permission required",
                    systemImage: isAccessibilityTrusted ? "checkmark.circle.fill" : "hand.raised.circle.fill"
                )
                .font(.headline)
                .foregroundStyle(isAccessibilityTrusted ? .green : .orange)

                Text("SmallDiff uses macOS Accessibility solely to detect your selected text in editable fields (such as TextEdit and Chrome textareas) and replace it after you confirm. Password fields are always ignored.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button("Request Access") {
                    _ = AccessibilityPermissions.isTrusted(prompt: true)
                    onRefreshTrust()
                }
                .buttonStyle(.borderedProminent)

                Button("Open System Settings") {
                    AccessibilityPermissions.openSystemSettings()
                }
                .buttonStyle(.bordered)

                Button("Re-check") {
                    onRefreshTrust()
                }
                .buttonStyle(.bordered)
            }

            Spacer()

            HStack {
                Text("Default model: local Ollama (http://127.0.0.1:11434)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: onFinish)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460, height: 290)
    }
}
