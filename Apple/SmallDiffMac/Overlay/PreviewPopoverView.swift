import SwiftUI
import SmallDiffCore

struct PreviewPopoverView: View {
    let state: RefineSessionState
    let onToggleDiff: () -> Void
    let onReplace: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onApproveConsent: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar

            switch state {
            case .idle:
                EmptyView()

            case .awaitingExternalConsent(let destination, _, _):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Confirm External Service", systemImage: "lock.shield")
                        .font(.system(size: 13, weight: .semibold))
                    Text("SmallDiff will send only your selected text to:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(destination)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    Text("Original and refined text are never stored by SmallDiff.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Cancel (Esc)", action: onCancel)
                            .buttonStyle(.bordered)
                        Button("Send & Remember (↩)", action: onApproveConsent)
                            .buttonStyle(.borderedProminent)
                    }
                }

            case .loading:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Refining selection…")
                        .font(.system(size: 13))
                    Spacer()
                    Button("Cancel (Esc)", action: onCancel)
                        .buttonStyle(.bordered)
                }
                .padding(.vertical, 6)

            case .preview(_, let outcome, let showDiff, let isSelectionStale):
                if isSelectionStale {
                    staleBanner
                }

                switch outcome {
                case .looksGood:
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Looks good")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Your text already reads naturally.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)

                    HStack {
                        Spacer()
                        Button("Close (Esc)", action: onCancel)
                            .buttonStyle(.bordered)
                    }

                case .refined(_, let revised, let segments):
                    ScrollView {
                        Group {
                            if showDiff {
                                Text(DiffAttributedText.render(segments: segments))
                            } else {
                                Text(revised)
                            }
                        }
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .frame(minHeight: 44, maxHeight: 190)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )

                    HStack(spacing: 8) {
                        Button(action: onToggleDiff) {
                            Label(showDiff ? "Preview" : "Diff", systemImage: showDiff ? "doc.text" : "text.badge.checkmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button("Cancel", action: onCancel)
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        Button("Replace ↩", action: onReplace)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isSelectionStale)
                    }
                }

            case .error(_, let error, let isSelectionStale):
                if isSelectionStale {
                    staleBanner
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error.userMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    if error.isRetryable {
                        Button("Retry", action: onRetry)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isSelectionStale)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.2), radius: 14, x: 0, y: 6)
        .padding(8)
    }

    private var headerBar: some View {
        HStack {
            Label("SmallDiff", systemImage: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var staleBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            Text("Selection changed — re-select text to replace.")
                .font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
    }
}
