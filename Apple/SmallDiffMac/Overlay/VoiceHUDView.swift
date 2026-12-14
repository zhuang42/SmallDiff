import SwiftUI
import SmallDiffCore

/// Floating non-activating SayKey Live Voice HUD for macOS.
/// Shares the exact 392pt footprint and native glass material language of `PreviewPopoverView`,
/// so single-pass Voice Editing transitions seamlessly into the Word Diff preview without layout jump.
struct VoiceHUDView: View {
    let state: MacVoiceHUDState
    let engineBadge: String
    let modeLabel: String
    var pushToTalkKeyLabel: String? = nil
    let onFinish: () -> Void
    let onCancel: () -> Void
    let onApproveConsent: () -> Void
    let onRetry: () -> Void
    let onOpenVoiceSettings: () -> Void

    private static let sculptedEnvelope: [Double] = [
        0.22, 0.34, 0.50, 0.72, 0.56, 0.88, 0.66, 0.96, 1.00,
        0.92, 0.78, 0.94, 0.64, 0.82, 0.54, 0.68, 0.38, 0.24
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: SmallDiffTokens.Spacing.popoverSectionGap) {
            headerBar
            bodySection
            footerBar
        }
        .padding(SmallDiffTokens.Spacing.popoverPadding)
        .frame(width: SmallDiffTokens.Popover.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.panel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.panel, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.24), radius: 18, x: 0, y: 8)
        .padding(SmallDiffTokens.Popover.shadowPadding)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusIndicatorColor)
                    .frame(width: 8, height: 8)
                Text(headerTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }

            Text(engineBadge)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .lineLimit(1)

            Spacer(minLength: 4)

            if case .listening(_, _, _, _, let elapsed) = state {
                Text(formatDuration(elapsed))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Text(modeLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: SmallDiffTokens.Popover.headerHeight)
    }

    private var headerTitle: String {
        let isEditing = state.sourceText?.isEmpty == false
        switch state {
        case .awaitingExternalConsent:
            return "Cloud Voice"
        case .connecting:
            return isEditing ? "Voice Edit" : "SayKey Live"
        case .listening:
            return isEditing ? "Voice Edit" : "SayKey Live"
        case .finalizing:
            return isEditing ? "Applying Edit" : "Finalizing"
        case .error:
            return "SayKey Voice"
        case .idle:
            return "SayKey Live"
        }
    }

    private var statusIndicatorColor: Color {
        switch state {
        case .listening:
            return .red
        case .connecting, .finalizing:
            return .accentColor
        case .awaitingExternalConsent:
            return .orange
        case .error:
            return .orange
        case .idle:
            return .secondary
        }
    }

    // MARK: - Body

    @ViewBuilder
    private var bodySection: some View {
        switch state {
        case .idle:
            EmptyView()

        case .awaitingExternalConsent(let destination, _, let sourceText):
            VStack(alignment: .leading, spacing: 6) {
                Text(sourceText == nil
                     ? "Stream live audio to \(destination)?"
                     : "Send selected text & voice edit to \(destination)?")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Audio is streamed only while recording and is never stored on disk. You can switch providers anytime in Voice Settings.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(SmallDiffTokens.Spacing.wellPadding)
            .frame(maxWidth: .infinity, minHeight: SmallDiffTokens.Popover.bodyMinHeight, alignment: .leading)
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
            )

        case .connecting(let sourceText):
            VStack(alignment: .leading, spacing: 8) {
                if let sourceText, !sourceText.isEmpty {
                    editingSourceSnippet(sourceText)
                }
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Connecting live stream… start speaking anytime")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(SmallDiffTokens.Spacing.wellPadding)
            .frame(maxWidth: .infinity, minHeight: SmallDiffTokens.Popover.bodyMinHeight, alignment: .leading)
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
            )

        case .listening(let sourceText, let interimText, let finalizedText, let audioLevel, _):
            VStack(alignment: .leading, spacing: 9) {
                if let sourceText, !sourceText.isEmpty {
                    editingSourceSnippet(sourceText)
                }

                waveformStrip(level: audioLevel)

                liveCaptionView(
                    isVoiceEditing: sourceText?.isEmpty == false,
                    finalizedText: finalizedText,
                    interimText: interimText
                )
            }
            .padding(SmallDiffTokens.Spacing.wellPadding)
            .frame(maxWidth: .infinity, minHeight: SmallDiffTokens.Popover.bodyMinHeight, alignment: .leading)
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
            )

        case .finalizing(let sourceText, let interimText):
            VStack(alignment: .leading, spacing: 8) {
                if let sourceText, !sourceText.isEmpty {
                    editingSourceSnippet(sourceText)
                }
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(interimText.isEmpty
                         ? (sourceText == nil ? "Finalizing bilingual transcript…" : "Generating single-pass edit…")
                         : interimText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(SmallDiffTokens.Spacing.wellPadding)
            .frame(maxWidth: .infinity, minHeight: SmallDiffTokens.Popover.bodyMinHeight, alignment: .leading)
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
            )

        case .error(let message, _, _):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(SmallDiffTokens.Spacing.wellPadding)
            .frame(maxWidth: .infinity, minHeight: SmallDiffTokens.Popover.bodyMinHeight, alignment: .leading)
            .background(
                Color.orange.opacity(0.08),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
            )
        }
    }

    private func editingSourceSnippet(_ sourceText: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "text.cursor")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("Editing: “\(sourceText)”")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func waveformStrip(level: Float) -> some View {
        let clamped = Double(min(1.0, max(0.18, level)))
        return HStack(spacing: 3.5) {
            ForEach(Array(Self.sculptedEnvelope.enumerated()), id: \.offset) { _, factor in
                let barHeight = max(4, 22 * factor * (0.38 + 0.62 * clamped))
                Capsule()
                    .fill(Color.accentColor.opacity(0.45 + 0.50 * factor))
                    .frame(width: 3, height: barHeight)
            }
        }
        .frame(height: 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.08), value: level)
    }

    @ViewBuilder
    private func liveCaptionView(isVoiceEditing: Bool, finalizedText: String, interimText: String) -> some View {
        if isVoiceEditing {
            if !interimText.isEmpty {
                Text("“\(interimText)”")
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Speak your edit instruction (e.g. “语气客气一点” or “change Tuesday to Wednesday”)…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            let hasFinal = !finalizedText.isEmpty
            let hasInterim = !interimText.isEmpty
            if hasFinal || hasInterim {
                Group {
                    if hasFinal && hasInterim {
                        Text(finalizedText)
                            .foregroundStyle(.primary)
                        + Text(" ")
                        + Text(interimText)
                            .foregroundStyle(.secondary)
                    } else if hasFinal {
                        Text(finalizedText)
                            .foregroundStyle(.primary)
                    } else {
                        Text(interimText)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 13))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Speak naturally in Chinese, English, or mixed ZH+EN…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button(action: onCancel) {
                HStack(spacing: 5) {
                    Text("Cancel")
                        .font(.system(size: 11.5, weight: .medium))
                    keycap("Esc")
                }
                .padding(.horizontal, 9)
                .frame(height: SmallDiffTokens.Popover.buttonHeight)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous))
            }
            .buttonStyle(.plain)

            Spacer()

            switch state {
            case .awaitingExternalConsent:
                Button(action: onApproveConsent) {
                    HStack(spacing: 5) {
                        Text("Allow & Speak")
                            .font(.system(size: 11.5, weight: .semibold))
                        keycap("↩", inverted: true)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: SmallDiffTokens.Popover.buttonHeight)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous))
                }
                .buttonStyle(.plain)

            case .connecting, .listening:
                Button(action: onFinish) {
                    HStack(spacing: 5) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9))
                        if let holdKey = pushToTalkKeyLabel {
                            Text(state.sourceText == nil ? "Release to Insert" : "Release to Edit")
                                .font(.system(size: 11.5, weight: .semibold))
                            keycap(holdKey, inverted: true)
                        } else {
                            Text(state.sourceText == nil ? "Done" : "Apply Edit")
                                .font(.system(size: 11.5, weight: .semibold))
                            keycap("↩", inverted: true)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: SmallDiffTokens.Popover.buttonHeight)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous))
                }
                .buttonStyle(.plain)

            case .finalizing:
                Text("Streaming complete…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

            case .error(_, let isMissingKey, _):
                if isMissingKey {
                    Button(action: onOpenVoiceSettings) {
                        Text("Voice Settings…")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .frame(height: SmallDiffTokens.Popover.buttonHeight)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: onRetry) {
                        Text("Try Again")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .frame(height: SmallDiffTokens.Popover.buttonHeight)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

            case .idle:
                EmptyView()
            }
        }
        .frame(height: SmallDiffTokens.Popover.footerHeight)
    }

    private func keycap(_ label: String, inverted: Bool = false) -> some View {
        Text(label)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(inverted ? Color.white.opacity(0.9) : Color.secondary)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(
                inverted ? Color.white.opacity(0.20) : Color.primary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.keycap, style: .continuous)
            )
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
