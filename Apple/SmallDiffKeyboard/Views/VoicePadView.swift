import SwiftUI
import UIKit
import SmallDiffCore
#if SMALLDIFF_IOS_TESTS
@testable import SmallDiffiOS
#endif

/// Voice-First primary input surface for SmallDiff Keyboard:
/// replaces the dense QWERTY grid with a calm, ergonomic Push/Tap-to-Speak pad
/// plus instant bilingual transcript preview & a compact bottom utility rail.
struct VoicePadView: View {
    let model: KeyboardStateModel
    let onStartVoiceCapture: () -> Void
    let onSwitchToQWERTY: () -> Void
    let onCharacter: (String) -> Void
    let onBackspace: () -> Void
    let onReturn: () -> Void
    let onAdvanceNextKeyboard: () -> Void
    let nextKeyboardTarget: AnyObject?
    let nextKeyboardAction: Selector?

    @Environment(\.colorScheme) private var colorScheme

    private var primaryKeycapFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.24) : Color(uiColor: .systemBackground)
    }

    private var secondaryKeycapFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.13) : Color(uiColor: .secondarySystemFill)
    }

    var body: some View {
        VStack(spacing: 10) {
            centerHeroArea
            bottomUtilityRail
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .frame(minHeight: SmallDiffTokens.Keyboard.previewContainerMinHeight)
    }

    @ViewBuilder
    private var centerHeroArea: some View {
        if let draft = model.previewDraft {
            readyDraftCard(draft)
        } else if model.isSecureField {
            restrictedStateCard(
                icon: "lock.shield.fill",
                tint: .secondary,
                title: "Password field protected",
                subtitle: "Voice input and Refine stay off in secure inputs.",
                actionTitle: "Switch to ABC Keyboard",
                action: onSwitchToQWERTY
            )
        } else if !model.hasFullAccess {
            restrictedStateCard(
                icon: "lock.open.fill",
                tint: .orange,
                title: "Allow Full Access for Cloud Voice",
                subtitle: "Enable in Settings → Keyboards → SmallDiff for voice input and Refine.",
                actionTitle: "Use Offline Keyboard",
                action: onSwitchToQWERTY
            )
        } else {
            speakHeroCard
        }
    }

    private func readyDraftCard(_ draft: VoiceDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(draft.providerLabel ?? model.voiceEngineBadge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Label("Ready to insert", systemImage: "checkmark.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.green)
            }

            ScrollView {
                Text(verbatim: draft.text)
                    .font(.system(size: 16))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 54, maxHeight: 74)

            HStack(spacing: 8) {
                Button("Discard") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.discardDraft()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onStartVoiceCapture()
                } label: {
                    Image(systemName: "mic.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Speak Again")

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    _ = model.insertDraft()
                } label: {
                    Label("Insert at Cursor", systemImage: "text.insert")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 146, alignment: .topLeading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
        )
    }

    private var speakHeroCard: some View {
        VStack(spacing: 10) {
            if model.availableDraft != nil && model.previewDraft == nil {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text(model.currentSelectionAnchor != nil
                         ? "Clear selection to insert voice draft, or tap Refine"
                         : "Voice draft ready — tap Review")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if model.currentSelectionAnchor == nil {
                        Button("Review") { model.openDraft() }
                            .font(.caption.weight(.semibold))
                    }
                }
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onStartVoiceCapture()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.white.opacity(0.20), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tap to Speak · 按键说话")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(model.voiceModeSubtitle)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "waveform")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 68)
                .background(
                    Color.accentColor,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .shadow(color: Color.accentColor.opacity(0.26), radius: 8, x: 0, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tap to Speak Chinese and English")

            Text(model.currentSelectionAnchor != nil
                 ? "English selected — tap Refine above, or tap Speak for voice input"
                 : "Chinese + English mixed dictation · Tap Insert once you return")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 146)
    }

    private func restrictedStateCard(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(tint)
            VStack(spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 146)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    /// Compact, 44pt-ergonomic bottom key rail: Globe, ABC Keyboard toggle, Space, Backspace, Return.
    private var bottomUtilityRail: some View {
        HStack(spacing: 6) {
            if model.needsInputModeSwitchKey {
                if let nextKeyboardTarget, let nextKeyboardAction {
                    NextKeyboardButton(target: nextKeyboardTarget, action: nextKeyboardAction)
                        .frame(width: 44, height: 42)
                } else {
                    Button(action: onAdvanceNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: 17))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 42)
                            .background(secondaryKeycapFill, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next Keyboard")
                }
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSwitchToQWERTY()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 14, weight: .medium))
                    Text("ABC")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(.primary)
                .frame(width: 64, height: 42)
                .background(secondaryKeycapFill, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch to QWERTY Keyboard")

            Button {
                onCharacter(" ")
            } label: {
                Text("space")
                    .font(.system(size: 15))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(primaryKeycapFill, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.10), radius: 0.5, x: 0, y: 1)
            }
            .buttonStyle(.plain)

            Button(action: onBackspace) {
                Image(systemName: "delete.left")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 46, height: 42)
                    .background(secondaryKeycapFill, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete")

            Button(action: onReturn) {
                Text("return")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 68, height: 42)
                    .background(secondaryKeycapFill, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
    }
}
