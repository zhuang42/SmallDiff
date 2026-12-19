import SwiftUI
import UIKit
import SmallDiffCore
#if SMALLDIFF_IOS_TESTS
@testable import SmallDiffiOS
#endif

/// Voice-First primary input surface for SmallDiff Keyboard (Route A):
/// - Arms background mic once (`smalldiff://dictate`), then dictates directly inside any app
///   with live streaming captions, reactive audio bars, instant auto-insert, and 1-tap Undo.
/// - Never blind-inserts if the field changed while speaking; surfaces a safe recovery card instead.
struct VoicePadView: View {
    let model: KeyboardStateModel
    let onOpenContainerURL: (URL) -> Void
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
        if model.isSecureField {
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
                title: "Allow Full Access for SayKey Voice",
                subtitle: "Enable in Settings → Keyboards → SmallDiff for live voice input and Refine.",
                actionTitle: "Use Offline Keyboard",
                action: onSwitchToQWERTY
            )
        } else if let recovery = model.recoveryTranscript {
            recoveryTranscriptCard(recovery)
        } else {
            switch model.dictationUIState {
            case .off:
                enableSessionHeroCard
            case .ready:
                readySpeakHeroCard(errorMessage: nil)
            case .failed(let message):
                readySpeakHeroCard(errorMessage: message)
            case .needsCloudConsent(let message):
                restrictedStateCard(
                    icon: "lock.shield.fill",
                    tint: Color.accentColor,
                    title: "Cloud Speech Consent Required",
                    subtitle: message,
                    actionTitle: "Allow in SmallDiff",
                    action: { onOpenContainerURL(SayKeyBridgeURL.consentURL) }
                )
            case .recording(let level, let partial, let elapsed, let isVoiceEdit):
                liveRecordingCard(level: level, partial: partial, elapsed: elapsed, isVoiceEdit: isVoiceEdit)
            case .processing(let isVoiceEdit):
                processingCard(isVoiceEdit: isVoiceEdit)
            }
        }
    }

    // MARK: - Route A Hero & Live States

    private var enableSessionHeroCard: some View {
        VStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                model.tapVoicePrimaryAction(openContainerURL: onOpenContainerURL)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "mic.badge.plus")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.white.opacity(0.20), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable SayKey Mic · 开启语音")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("Arm once · 5 min direct dictation without leaving apps")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 68)
                .background(
                    Color.accentColor,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .shadow(color: Color.accentColor.opacity(0.26), radius: 8, x: 0, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Enable SayKey Background Microphone")

            Text(model.voiceModeSubtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 146)
    }

    private func readySpeakHeroCard(errorMessage: String?) -> some View {
        VStack(spacing: 8) {
            if let errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: Capsule())
            } else if model.canUndoLastInsertion, let undo = model.lastUndoInsertion {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Text("Inserted “\(undo.previewText)”")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        _ = model.undoLastInsertion()
                    } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.green.opacity(0.12), in: Capsule())
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                model.tapVoicePrimaryAction(openContainerURL: onOpenContainerURL)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.white.opacity(0.20), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.canVoiceEditSelection ? "Speak to Edit · 语音修改选中" : "Tap to Speak · 按键说话")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Text("Mic Ready · \(model.voiceModeSubtitle)")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.90))
                                .lineLimit(1)
                        }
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
            .accessibilityLabel("Tap to Speak Directly in Keyboard")

            Text(model.canVoiceEditSelection
                 ? "Speak your edit instruction or tap Refine above"
                 : "Auto-inserts right at your cursor with 1-tap Undo")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 146)
    }

    private func liveRecordingCard(
        level: Float,
        partial: String,
        elapsed: Int,
        isVoiceEdit: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                    Text(isVoiceEdit ? "VOICE EDIT" : "LIVE")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.14), in: Capsule())

                liveWaveformBars(level: level)

                Spacer(minLength: 4)

                Text(formatElapsed(elapsed))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(elapsed >= 50 ? Color.orange : Color.red)
            }

            ScrollView {
                Text(partial.isEmpty
                     ? (isVoiceEdit ? "Speak your edit (e.g. “语气更委婉一点”)…" : "Listening… 中英混杂实时识别中")
                     : partial)
                    .font(.system(size: 15))
                    .foregroundStyle(partial.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 48, maxHeight: 64)

            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.cancelDictation()
                } label: {
                    Label("Cancel", systemImage: "xmark")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    model.stopDictation()
                } label: {
                    Label(isVoiceEdit ? "Stop & Apply" : "Stop & Insert", systemImage: "stop.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 146, alignment: .topLeading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.35), lineWidth: 1)
        )
    }

    private func processingCard(isVoiceEdit: Bool) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text(isVoiceEdit ? "Applying voice edit…" : "Finalizing & inserting…")
                        .font(.subheadline.weight(.semibold))
                    Text(model.voiceEngineBadge)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button("Cancel") {
                model.cancelDictation()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 146)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private func recoveryTranscriptCard(_ recovery: KeyboardRecoveryTranscript) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(recovery.engineBadge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Label("Field changed · Review", systemImage: "exclamationmark.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }

            ScrollView {
                Text(verbatim: recovery.text)
                    .font(.system(size: 16))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 50, maxHeight: 70)

            HStack(spacing: 8) {
                Button("Discard") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.discardRecoveryTranscript()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    _ = model.insertRecoveryTranscript()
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
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
        )
    }

    private func liveWaveformBars(level: Float) -> some View {
        let clamped = CGFloat(max(0.16, min(1.0, level)))
        let profile: [CGFloat] = [0.35, 0.65, 0.95, 0.72, 1.0, 0.80, 0.55, 0.88, 0.45]

        return HStack(spacing: 3) {
            ForEach(0..<profile.count, id: \.self) { index in
                Capsule()
                    .fill(Color.red)
                    .frame(width: 3, height: max(4, 18 * clamped * profile[index]))
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 18)
    }

    private func formatElapsed(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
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
