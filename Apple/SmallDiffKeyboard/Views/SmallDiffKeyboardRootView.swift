import SwiftUI
import UIKit
import SmallDiffCore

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
            } else if model.currentSelectionAnchor == nil && !model.sessionState.isVisible {
                Text("Select text to refine")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if model.sessionState.isLoading {
                Button("Cancel", action: model.cancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if !model.sessionState.isVisible {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.tapRefine()
                } label: {
                    HStack(spacing: 5) {
                        SmallDiffMarkView(size: 12, monochrome: true)
                        Text("Refine")
                            .font(.system(size: 13, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!model.canTapRefine)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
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
                    Text("Refining selection…")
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
                        Text("No replacement needed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)

                    HStack {
                        Spacer()
                        Button("Done", action: model.cancel)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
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
                        .font(.system(size: 15))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .frame(maxHeight: 135)
                    .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 8))

                    HStack(spacing: 8) {
                        Button {
                            model.toggleDiff()
                        } label: {
                            Label(showDiff ? "Preview" : "Diff", systemImage: showDiff ? "doc.text" : "text.badge.checkmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button("Cancel", action: model.cancel)
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        Button("Replace") {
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
