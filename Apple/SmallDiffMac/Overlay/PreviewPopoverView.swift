import AppKit
import SwiftUI
import SmallDiffCore

struct PreviewPopoverView: View {
    let state: RefineSessionState
    let modelLabel: String
    let onToggleDiff: () -> Void
    let onReplace: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onApproveConsent: () -> Void

    @State private var didCopyFallback = false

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
                            .controlSize(.small)
                        Button("Send & Remember ↩", action: onApproveConsent)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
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
                        .controlSize(.small)
                }
                .padding(.vertical, 6)

            case .preview(_, let outcome, let showDiff, let isSelectionStale):
                if isSelectionStale {
                    staleBanner
                }

                switch outcome {
                case .looksGood:
                    HStack(spacing: 9) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Looks good")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Your text already reads naturally.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)

                    HStack {
                        Spacer()
                        Button("Done ↩", action: onCancel)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                case .refined(_, let revised, let segments):
                    let editCount = segments.filter { $0.operation != .equal }.count

                    ScrollView {
                        Group {
                            if showDiff {
                                Text(DiffAttributedText.render(segments: segments))
                            } else {
                                Text(revised)
                            }
                        }
                        .font(.system(size: 13))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                    }
                    .frame(minHeight: 46, maxHeight: 200)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.82), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                    )

                    HStack(spacing: 8) {
                        Button(action: onToggleDiff) {
                            Label(showDiff ? "Preview" : "Diff", systemImage: showDiff ? "doc.text" : "text.badge.checkmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if editCount > 0 {
                            Text("\(editCount) \(editCount == 1 ? "change" : "changes")")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isSelectionStale {
                            Button(didCopyFallback ? "Copied" : "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(revised, forType: .string)
                                didCopyFallback = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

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
                        .padding(.top, 1)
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
        .padding(13)
        .frame(width: 376)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.22), radius: 15, x: 0, y: 6)
        .padding(12)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            SmallDiffMarkView(size: 13)
            Text("SmallDiff")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            if !modelLabel.isEmpty {
                Text(modelLabel)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cancel (Esc)")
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
