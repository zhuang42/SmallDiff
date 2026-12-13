import AppKit
import SwiftUI
import SmallDiffCore

struct PreviewPopoverView: View {
    let state: RefineSessionState
    let activeStyle: RefineStyle
    let modelLabel: String
    var capturedCurrentSentence: Bool = false
    let onSwitchStyle: (RefineStyle) -> Void
    let onToggleDiff: () -> Void
    let onReplace: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onApproveConsent: () -> Void

    @State private var didCopyFallback = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerBar

            switch state {
            case .idle:
                EmptyView()

            case .awaitingExternalConsent(let destination, _, _):
                VStack(alignment: .leading, spacing: 9) {
                    Label("Confirm External Service", systemImage: "lock.shield")
                        .font(.system(size: 13, weight: .semibold))
                    Text("SmallDiff sends only your selected text to:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(destination)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    Text("Original and refined text are never stored by SmallDiff.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Spacer()
                        Button("Cancel", action: onCancel)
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
                    VStack(alignment: .leading, spacing: 1) {
                        Text(activeStyle == .native ? "Rewriting in Native English…" : "Refining selection…")
                            .font(.system(size: 13, weight: .medium))
                        if capturedCurrentSentence {
                            Text("Current sentence selected")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.vertical, 8)

            case .preview(_, let outcome, let showDiff, let isSelectionStale):
                if isSelectionStale {
                    staleBanner
                } else if capturedCurrentSentence {
                    HStack(spacing: 5) {
                        Image(systemName: "text.cursor")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text("Grabbed current sentence around cursor")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                switch outcome {
                case .looksGood:
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Looks good")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(activeStyle == .minimal
                                 ? "Grammar and spelling look clean."
                                 : "Already sounds natural and idiomatic.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 8) {
                        if activeStyle == .minimal {
                            Button {
                                onSwitchStyle(.native)
                            } label: {
                                Label("Make sound more Native (N)", systemImage: "wand.and.stars")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Spacer()
                        Button("Done ↩", action: onCancel)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }

                case .refined(_, let revised, let segments):
                    let editCount = segments.filter { $0.operation != .equal && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count

                    ScrollView {
                        EditorialDiffView(
                            outcome: outcome,
                            showDiff: showDiff,
                            style: activeStyle,
                            fontSize: 13.5
                        )
                        .textSelection(.enabled)
                        .padding(10)
                    }
                    .frame(minHeight: 50, maxHeight: 210)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.86), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                    )

                    HStack(spacing: 8) {
                        Button(action: onToggleDiff) {
                            HStack(spacing: 4) {
                                Image(systemName: showDiff ? "doc.text" : "text.badge.checkmark")
                                    .font(.system(size: 11))
                                Text(showDiff ? "Clean" : "Diff")
                                Text("D")
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if outcome.isFullSentenceRewrite {
                            Text("Rewrite")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        } else if editCount > 0 {
                            Text("\(editCount) \(editCount == 1 ? "edit" : "edits")")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 4)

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
                HStack(spacing: 8) {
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
        .padding(14)
        .frame(width: 392)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.22), radius: 16, x: 0, y: 6)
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
                    .background(Color.secondary.opacity(0.13), in: Capsule())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            styleSwitchControl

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

    private var styleSwitchControl: some View {
        HStack(spacing: 2) {
            ForEach(RefineStyle.allCases) { style in
                let selected = (activeStyle == style)
                Button {
                    onSwitchStyle(style)
                } label: {
                    Text(style.displayName)
                        .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.clear),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .help("Switch between Minimal and Native styles (N)")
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
