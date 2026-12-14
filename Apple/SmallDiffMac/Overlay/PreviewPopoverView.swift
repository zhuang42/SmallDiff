import AppKit
import SwiftUI
import SmallDiffCore

/// Crisp native-accent primary button style that stays vibrant Apple System Blue even inside
/// a macOS `NonActivatingPanel` (where standard AppKit `.borderedProminent` grays out because the panel is non-key).
private struct PopoverPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(isEnabled ? 1.0 : 0.65))
            .padding(.horizontal, 10)
            .frame(minHeight: SmallDiffTokens.Popover.buttonHeight)
            .background(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                    .fill(Color.accentColor.opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1.0) : 0.40))
            )
    }
}

private struct PopoverSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.primary.opacity(isEnabled ? 0.92 : 0.45))
            .padding(.horizontal, 9)
            .frame(minHeight: SmallDiffTokens.Popover.buttonHeight)
            .background(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : 0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
    }
}

private struct PopoverKeycapBadge: View {
    let key: String
    var onPrimary: Bool = false

    var body: some View {
        Text(key)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(onPrimary ? Color.white.opacity(0.92) : Color.secondary)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(
                onPrimary ? Color.white.opacity(0.20) : Color.primary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.keycap, style: .continuous)
            )
    }
}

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

    private var isSelectionStale: Bool {
        switch state {
        case .preview(_, _, _, let stale), .error(_, _, let stale):
            return stale
        default:
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SmallDiffTokens.Spacing.popoverSectionGap) {
            headerBar

            if isSelectionStale {
                staleBanner
            }

            if state != .idle {
                bodyWell
                footerBar
            }
        }
        .padding(SmallDiffTokens.Spacing.popoverPadding)
        .frame(width: SmallDiffTokens.Popover.width)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.panel, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.panel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.panel, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.22), radius: 16, x: 0, y: 6)
        .padding(SmallDiffTokens.Popover.shadowPadding)
        .onChange(of: state) { _, _ in
            didCopyFallback = false
        }
    }

    // MARK: - Zone 1: Fixed-Height Header Bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            SmallDiffMarkView(size: 13)
            Text("SmallDiff")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .fixedSize()

            if !modelLabel.isEmpty {
                Text(modelLabel)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.13), in: Capsule())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            styleSwitchControl
                .fixedSize()
                .layoutPriority(1)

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
        .frame(height: SmallDiffTokens.Popover.headerHeight)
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
                        .padding(.horizontal, 7.5)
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

    // MARK: - Zone 2: Unified Inset Content Well

    private var bodyWell: some View {
        Group {
            switch state {
            case .idle:
                EmptyView()

            case .loading:
                HStack(spacing: 11) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(capturedCurrentSentence ? "Refining current sentence…" : "Refining selection…")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("Only your selected text is sent.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(SmallDiffTokens.Spacing.wellPadding)

            case .awaitingExternalConsent(let destination, _, _):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.accentColor)
                        Text("Confirm External Service")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text(destination)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control - 1, style: .continuous)
                        )
                    Text("Only selected text is sent. Original and refined text are never stored.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(SmallDiffTokens.Spacing.wellPadding)

            case .preview(_, let outcome, let showDiff, _):
                switch outcome {
                case .looksGood:
                    HStack(spacing: 11) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Looks good")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(activeStyle == .minimal
                                 ? "Grammar and spelling look clean."
                                 : "Already sounds natural.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(SmallDiffTokens.Spacing.wellPadding)

                case .refined(let original, let revised, _):
                    let newlineCount = original.filter { $0 == "\n" }.count + revised.filter { $0 == "\n" }.count
                    let needsScroll = (original.count + revised.count > 440) || (newlineCount >= 6)

                    let diffBlock = EditorialDiffView(
                        outcome: outcome,
                        showDiff: showDiff,
                        style: activeStyle,
                        fontSize: 13.5
                    )
                    .textSelection(.enabled)
                    .padding(SmallDiffTokens.Spacing.wellPadding)

                    if needsScroll {
                        ScrollView {
                            diffBlock
                        }
                        .frame(height: SmallDiffTokens.Popover.bodyScrollHeight)
                    } else {
                        diffBlock
                    }
                }

            case .error(_, let error, _):
                HStack(alignment: .center, spacing: 11) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Refinement Failed")
                            .font(.system(size: 13, weight: .semibold))
                        Text(error.userMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(SmallDiffTokens.Spacing.wellPadding)
            }
        }
        .frame(
            maxWidth: .infinity,
            minHeight: SmallDiffTokens.Popover.bodyMinHeight,
            alignment: .leading
        )
        .background(
            Color(nsColor: .textBackgroundColor).opacity(0.86),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        )
    }

    // MARK: - Zone 3: Fixed-Height Unified Footer Bar

    private var footerBar: some View {
        HStack(spacing: 8) {
            switch state {
            case .idle:
                EmptyView()

            case .loading:
                HStack(spacing: 5) {
                    PopoverKeycapBadge(key: "Esc")
                    Text("to cancel")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("Cancel", action: onCancel)
                    .buttonStyle(PopoverSecondaryButtonStyle())
                    .fixedSize()

            case .awaitingExternalConsent:
                Text("Saved per host")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Cancel", action: onCancel)
                    .buttonStyle(PopoverSecondaryButtonStyle())
                    .fixedSize()
                Button(action: onApproveConsent) {
                    HStack(spacing: 5) {
                        Text("Send & Remember")
                        PopoverKeycapBadge(key: "↩", onPrimary: true)
                    }
                }
                .buttonStyle(PopoverPrimaryButtonStyle())
                .fixedSize()

            case .preview(_, let outcome, let showDiff, let isStale):
                switch outcome {
                case .looksGood:
                    if activeStyle == .minimal && !isStale {
                        Button {
                            onSwitchStyle(.native)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 11))
                                Text("Try Native")
                                PopoverKeycapBadge(key: "N")
                            }
                        }
                        .buttonStyle(PopoverSecondaryButtonStyle())
                        .fixedSize()
                    } else {
                        HStack(spacing: 4) {
                            if capturedCurrentSentence {
                                Image(systemName: "text.cursor")
                                    .font(.system(size: 10))
                            }
                            Text("No edits needed")
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Button(action: onCancel) {
                        HStack(spacing: 5) {
                            Text("Done")
                            PopoverKeycapBadge(key: "↩", onPrimary: true)
                        }
                    }
                    .buttonStyle(PopoverPrimaryButtonStyle())
                    .fixedSize()

                case .refined(_, let revised, let segments):
                    let editCount = DiffAttributedText.logicalEditCount(segments: segments)

                    Button(action: onToggleDiff) {
                        HStack(spacing: 5) {
                            Image(systemName: showDiff ? "doc.text" : "text.badge.checkmark")
                                .font(.system(size: 11))
                            Text(showDiff ? "Clean" : "Diff")
                            PopoverKeycapBadge(key: "D")
                        }
                    }
                    .buttonStyle(PopoverSecondaryButtonStyle())
                    .fixedSize()

                    if !isStale {
                        if outcome.isFullSentenceRewrite {
                            HStack(spacing: 4) {
                                if capturedCurrentSentence {
                                    Image(systemName: "text.cursor")
                                        .font(.system(size: 10))
                                }
                                Text("Rewrite")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        } else if editCount > 0 {
                            HStack(spacing: 4) {
                                if capturedCurrentSentence {
                                    Image(systemName: "text.cursor")
                                        .font(.system(size: 10))
                                }
                                Text("\(editCount) \(editCount == 1 ? "edit" : "edits")")
                                    .font(.system(size: 11))
                            }
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        }
                    }

                    Spacer(minLength: 4)

                    Button("Cancel", action: onCancel)
                        .buttonStyle(PopoverSecondaryButtonStyle())
                        .fixedSize()

                    if isStale {
                        Button(didCopyFallback ? "Copied" : "Copy Result") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(revised, forType: .string)
                            didCopyFallback = true
                        }
                        .buttonStyle(PopoverPrimaryButtonStyle())
                        .fixedSize()
                    } else {
                        Button(action: onReplace) {
                            HStack(spacing: 5) {
                                Text("Replace")
                                PopoverKeycapBadge(key: "↩", onPrimary: true)
                            }
                        }
                        .buttonStyle(PopoverPrimaryButtonStyle())
                        .fixedSize()
                    }
                }

            case .error(_, let error, let isStale):
                Text(isStale ? "Re-select text to retry" : "Original text unchanged")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Cancel", action: onCancel)
                    .buttonStyle(PopoverSecondaryButtonStyle())
                    .fixedSize()
                if error.isRetryable {
                    Button("Retry", action: onRetry)
                        .buttonStyle(PopoverPrimaryButtonStyle())
                        .disabled(isStale)
                        .fixedSize()
                }
            }
        }
        .frame(height: SmallDiffTokens.Popover.footerHeight)
    }

    private var staleBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            Text("Selection changed — re-select text or copy result.")
                .font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.orange.opacity(0.14),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
        )
    }
}
