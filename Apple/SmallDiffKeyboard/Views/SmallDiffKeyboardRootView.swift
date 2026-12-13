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

            if model.sessionState.isVisible {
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
    }

    private var keyboardBackdropColor: Color {
        if #available(iOS 26.0, *) {
            return .clear
        }
        return Color(uiColor: .secondarySystemBackground)
    }

    private var topActionBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                SmallDiffMarkView(size: 14)
                Text("SmallDiff")
                    .font(.system(size: 13, weight: .semibold))
            }

            if model.sessionState.isLoading {
                Spacer(minLength: 4)
                Button("Cancel", action: model.cancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if model.sessionState.isVisible {
                Spacer(minLength: 4)
                styleSwitchControl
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
        .frame(height: 38)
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

    @ViewBuilder
    private var inKeyboardPreviewPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.sessionState {
            case .idle:
                EmptyView()

            case .awaitingExternalConsent(let destination, _, _):
                VStack(alignment: .leading, spacing: 6) {
                    Label("Send to External Service?", systemImage: "lock.shield")
                        .font(.subheadline.weight(.semibold))
                    Text("Only your selected text will be sent to \(destination). SmallDiff does not store text.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Cancel", action: model.cancel)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Spacer()
                        Button("Send & Remember", action: model.approveExternalConsent)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }

            case .loading:
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text(model.activeStyle == .native ? "Rewriting in Native English…" : "Refining selection…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)

            case .preview(_, let outcome, let showDiff, let isSelectionStale):
                if isSelectionStale {
                    staleWarningBanner
                }

                switch outcome {
                case .looksGood:
                    VStack(spacing: 6) {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.green)
                        Text("Looks good")
                            .font(.headline)
                        Text(model.activeStyle == .minimal
                             ? "Grammar and spelling look clean."
                             : "Already sounds natural.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)

                    HStack(spacing: 8) {
                        if model.activeStyle == .minimal && !isSelectionStale {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                model.switchStyle(.native)
                            } label: {
                                Label("Try Native", systemImage: "wand.and.stars")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Spacer()
                        Button("Done", action: model.cancel)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }

                case .refined:
                    ScrollView {
                        EditorialDiffView(
                            outcome: outcome,
                            showDiff: showDiff,
                            style: model.activeStyle,
                            fontSize: 15,
                            compact: true
                        )
                        .padding(9)
                    }
                    .frame(maxHeight: 136)
                    .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 8))

                    HStack(spacing: 8) {
                        Button {
                            model.toggleDiff()
                        } label: {
                            Label(showDiff ? "Clean" : "Diff", systemImage: showDiff ? "doc.text" : "text.badge.checkmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button("Cancel", action: model.cancel)
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        Button("Replace") {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            _ = model.confirmReplace()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isSelectionStale)
                    }
                }

            case .error(_, let error, let isSelectionStale):
                if isSelectionStale {
                    staleWarningBanner
                }
                ScrollView {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error.userMessage)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(8)
                }
                .frame(maxHeight: 120)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 8))

                HStack {
                    Button("Back to Keyboard", action: model.cancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer()
                    if error.isRetryable {
                        Button("Retry", action: model.retry)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isSelectionStale)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .frame(minHeight: 196)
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
        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
    }
}
