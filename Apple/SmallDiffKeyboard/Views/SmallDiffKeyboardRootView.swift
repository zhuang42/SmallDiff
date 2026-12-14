import SwiftUI
import UIKit
import SmallDiffCore
#if SMALLDIFF_IOS_TESTS
@testable import SmallDiffiOS
#endif

struct SmallDiffKeyboardRootView: View {
    let model: KeyboardStateModel
    let onAdvanceNextKeyboard: () -> Void
    let nextKeyboardTarget: AnyObject?
    let nextKeyboardAction: Selector?

    var body: some View {
        VStack(spacing: 6) {
            topActionBar

            if let draft = model.previewDraft {
                voicePreview(draft.text)
            } else if model.sessionState.isVisible {
                inKeyboardPreviewPanel
            } else {
                EnglishQWERTYView(
                    needsInputModeSwitchKey: model.needsInputModeSwitchKey,
                    onCharacter: { model.typeText($0) },
                    onBackspace: { model.backspace() },
                    onReturn: { model.typeText("\n") },
                    onAdvanceNextKeyboard: onAdvanceNextKeyboard,
                    nextKeyboardTarget: nextKeyboardTarget,
                    nextKeyboardAction: nextKeyboardAction
                )
            }
        }
        .padding(.top, 6)
        .background(keyboardBackdropColor)
        .task(id: model.availableDraft?.id) {
            guard let draft = model.availableDraft else { return }
            try? await Task.sleep(for: .seconds(max(0, draft.expires.timeIntervalSinceNow)))
            if !Task.isCancelled { model.expireDraft(draft.id) }
        }
    }

    private func voicePreview(_ text: String) -> some View {
        VStack(spacing: 8) {
            ScrollView {
                Text(verbatim: text)
                    .font(.system(size: 15))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SmallDiffTokens.Spacing.wellPadding)
            }
            .frame(height: SmallDiffTokens.Keyboard.wellHeight)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell)
            )
            HStack {
                Button("Cancel", action: model.closeDraft).buttonStyle(.bordered)
                Spacer()
                Button("Insert at Cursor") { _ = model.insertDraft() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
            .frame(height: SmallDiffTokens.Keyboard.footerHeight)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .frame(minHeight: SmallDiffTokens.Keyboard.previewContainerMinHeight)
    }

    private var keyboardBackdropColor: Color {
        if #available(iOS 26.0, *) {
            return .clear
        }
        return Color(uiColor: .secondarySystemBackground)
    }

    private var isSelectionStale: Bool {
        switch model.sessionState {
        case .preview(_, _, _, let stale), .error(_, _, let stale):
            return stale
        default:
            return false
        }
    }

    private var topActionBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                SmallDiffMarkView(size: 14)
                Text("SmallDiff")
                    .font(.system(size: 13, weight: .semibold))
            }

            if model.previewDraft != nil {
                Spacer()
                Label("Voice draft", systemImage: "waveform").font(.caption.weight(.semibold))
            } else if model.sessionState.isVisible {
                Spacer(minLength: 4)
                styleSwitchControl
                    .opacity(model.sessionState.isLoading ? 0.60 : 1.0)
            } else {
                if model.isSecureField {
                    Text("Password field")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !model.hasFullAccess {
                    Text("Full Access Off")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                } else if model.canPreviewDraft && model.currentSelectionAnchor == nil {
                    Button("Voice draft", systemImage: "waveform", action: model.openDraft)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                } else if model.currentSelectionAnchor == nil {
                    Text("Select text to refine")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.tapRefine()
                } label: {
                    HStack(spacing: 5) {
                        SmallDiffMarkView(size: 12, monochrome: true)
                        Text("Refine")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!model.canTapRefine)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: SmallDiffTokens.Keyboard.topBarHeight)
    }

    private var styleSwitchControl: some View {
        HStack(spacing: 2) {
            ForEach(RefineStyle.allCases) { style in
                let selected = (model.activeStyle == style)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.switchStyle(style)
                } label: {
                    Text(style.displayName)
                        .font(.caption.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.clear),
                            in: Capsule()
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }

    /// Unified 3-zone in-keyboard panel matching macOS Popover geometry:
    /// identical inset surface well + fixed-height footer across loading, looksGood, refined, error, and consent.
    private var inKeyboardPreviewPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isSelectionStale {
                staleWarningBanner
            }

            keyboardBodyWell
            keyboardFooterBar
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .frame(minHeight: SmallDiffTokens.Keyboard.previewContainerMinHeight)
    }

    private var keyboardBodyWell: some View {
        let wellHeight: CGFloat = isSelectionStale
            ? SmallDiffTokens.Keyboard.wellHeight - 28
            : SmallDiffTokens.Keyboard.wellHeight

        return Group {
            switch model.sessionState {
            case .idle:
                EmptyView()

            case .loading:
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.activeStyle == .native ? "Rewriting in Native English…" : "Refining selection…")
                            .font(.subheadline.weight(.semibold))
                        Text("Only your selected text is sent.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(SmallDiffTokens.Spacing.wellPadding)

            case .awaitingExternalConsent(let destination, _, _):
                VStack(alignment: .leading, spacing: 6) {
                    Label("Confirm External Service", systemImage: "lock.shield.fill")
                        .font(.subheadline.weight(.semibold))
                    Text(destination)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control - 1, style: .continuous)
                        )
                    Text("Only your selected text is sent. Refine does not save your selection.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(SmallDiffTokens.Spacing.wellPadding)

            case .preview(_, let outcome, let showDiff, _):
                switch outcome {
                case .looksGood:
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Looks good")
                                .font(.headline)
                            Text(model.activeStyle == .minimal
                                 ? "Grammar and spelling look clean."
                                 : "Already sounds natural and idiomatic.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(SmallDiffTokens.Spacing.wellPadding)

                case .refined:
                    ScrollView {
                        EditorialDiffView(
                            outcome: outcome,
                            showDiff: showDiff,
                            style: model.activeStyle,
                            fontSize: 15,
                            compact: true
                        )
                        .padding(8)
                    }
                }

            case .error(_, let error, _):
                ScrollView {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Refinement Failed")
                                .font(.subheadline.weight(.semibold))
                            Text(error.userMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(SmallDiffTokens.Spacing.wellPadding)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: wellHeight, maxHeight: wellHeight, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        )
    }

    private var keyboardFooterBar: some View {
        HStack(spacing: 8) {
            switch model.sessionState {
            case .idle:
                EmptyView()

            case .loading:
                Text("Analyzing selection")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Cancel", action: model.cancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

            case .awaitingExternalConsent:
                Button("Cancel", action: model.cancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer(minLength: 4)
                Button("Send & Remember", action: model.approveExternalConsent)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

            case .preview(_, let outcome, let showDiff, let isStale):
                switch outcome {
                case .looksGood:
                    if model.activeStyle == .minimal && !isStale {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            model.switchStyle(.native)
                        } label: {
                            Label("Try Native", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Text("No edits needed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button("Done", action: model.cancel)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                case .refined(_, _, let segments):
                    let editCount = DiffAttributedText.logicalEditCount(segments: segments)

                    Button {
                        model.toggleDiff()
                    } label: {
                        Label(showDiff ? "Clean" : "Diff", systemImage: showDiff ? "doc.text" : "text.badge.checkmark")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !isStale {
                        if outcome.isFullSentenceRewrite {
                            Text("Rewrite")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        } else if editCount > 0 {
                            Text("\(editCount) \(editCount == 1 ? "edit" : "edits")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 4)

                    Button("Cancel", action: model.cancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                    Button("Replace") {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        _ = model.confirmReplace()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isStale)
                }

            case .error(_, let error, let isStale):
                Button("Cancel", action: model.cancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer(minLength: 4)
                if error.isRetryable {
                    Button("Retry", action: model.retry)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isStale)
                }
            }
        }
        .frame(height: SmallDiffTokens.Keyboard.footerHeight)
    }

    private var staleWarningBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            Text("Selection changed — re-select text to replace.")
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.orange.opacity(0.16),
            in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
        )
    }
}
