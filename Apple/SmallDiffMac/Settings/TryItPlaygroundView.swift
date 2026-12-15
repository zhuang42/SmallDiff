import SwiftUI
import SmallDiffCore

/// Built-in interactive workbench inside SmallDiff so users can immediately test Minimal vs Native
/// refinement on both classic typos and Chinglish expressions with live Editorial Diff, Replace, and Undo.
struct TryItPlaygroundView: View {
    let coordinator: SmallDiffMacCoordinator

    private struct Sample: Identifiable {
        let id = UUID()
        let label: String
        let text: String
        let recommendedStyle: RefineStyle
    }

    private let samples: [Sample] = [
        Sample(label: "Typo", text: "I’ll probally miss standup today.", recommendedStyle: .minimal),
        Sample(label: "Chinglish PR", text: "Please help me review this PR when you are convenient.", recommendedStyle: .native),
        Sample(label: "Chinglish Sync", text: "Can we make a quick sync? I have some questions want to discuss with you.", recommendedStyle: .native),
        Sample(label: "Code + ?", text: "Can you explain me why retry_count is 3?", recommendedStyle: .minimal),
        Sample(label: "Natural", text: "I might need another day.", recommendedStyle: .minimal)
    ]

    @State private var draftText: String
    @State private var selectedStyle: RefineStyle
    @State private var previousTextBeforeReplace: String?
    @State private var refinedSourceText: String?
    @State private var isLoading: Bool = false
    @State private var showDiff: Bool
    @State private var outcome: RefineOutcome?
    @State private var errorMessage: String?
    @State private var pendingExternalConsent: (destination: String, originKey: String)?
    @State private var latencyMs: Int?
    @State private var activeRequestID: UUID?
    @State private var inFlightTask: Task<Void, Never>?

    init(
        coordinator: SmallDiffMacCoordinator,
        initialDraft: String = "Please help me review this PR when you are convenient.",
        initialStyle: RefineStyle = .native,
        initialOutcome: RefineOutcome? = nil,
        initialShowDiff: Bool = true,
        initialLatencyMs: Int? = nil
    ) {
        self.coordinator = coordinator
        _draftText = State(initialValue: initialDraft)
        _selectedStyle = State(initialValue: initialStyle)
        _outcome = State(initialValue: initialOutcome)
        _showDiff = State(initialValue: initialShowDiff)
        _refinedSourceText = State(initialValue: initialOutcome != nil ? initialDraft : nil)
        _latencyMs = State(initialValue: initialLatencyMs)
    }

    private var isDraftEditedSinceRefine: Bool {
        guard let refinedSourceText else { return false }
        return refinedSourceText != draftText
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SmallDiffTokens.Spacing.sectionGap) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live Workbench")
                            .font(.headline)
                        Text("Compare Minimal fixes vs Native rewrites before using SmallDiff in other apps.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(coordinator.shortActiveModelLabel)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.13), in: Capsule())
                        .foregroundStyle(.secondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(samples) { sample in
                            Button(sample.label) {
                                cancelInFlight()
                                draftText = sample.text
                                selectedStyle = sample.recommendedStyle
                                previousTextBeforeReplace = nil
                                refinedSourceText = nil
                                outcome = nil
                                errorMessage = nil
                                pendingExternalConsent = nil
                                latencyMs = nil
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        if let previous = previousTextBeforeReplace {
                            Button {
                                draftText = previous
                                previousTextBeforeReplace = nil
                            } label: {
                                Label("Undo", systemImage: "arrow.uturn.backward")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                TextEditor(text: $draftText)
                    .font(.system(size: 13.5))
                    .scrollContentBackground(.hidden)
                    .padding(9)
                    .frame(height: 82)
                    .background(
                        Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                    )

                HStack(spacing: 10) {
                    Picker("", selection: $selectedStyle) {
                        ForEach(RefineStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 152)

                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                        Text("Refining…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel", action: cancelInFlight)
                            .buttonStyle(.bordered)
                    } else {
                        if let latencyMs {
                            Text("\(latencyMs) ms")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            requestRefineWithConsentCheck()
                        } label: {
                            HStack(spacing: 6) {
                                SmallDiffMarkView(size: 13, monochrome: true)
                                Text("Refine (\(selectedStyle.displayName))")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                resultCard
            }
            .padding(SmallDiffTokens.Spacing.pagePadding)
        }
        .onDisappear {
            cancelInFlight()
        }
    }

    @ViewBuilder
    private var resultCard: some View {
        if let consent = pendingExternalConsent {
            VStack(alignment: .leading, spacing: 8) {
                Label("Confirm External Service", systemImage: "lock.shield")
                    .font(.subheadline.weight(.semibold))
                Text("SmallDiff will send only the workbench text above to \(consent.destination). SmallDiff never stores your text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") {
                        pendingExternalConsent = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Send & Remember") {
                        coordinator.configManager.recordConsent(forOrigin: consent.originKey)
                        pendingExternalConsent = nil
                        runRefine()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(SmallDiffTokens.Spacing.cardPadding)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.30), lineWidth: 1)
            )
        } else if let errorMessage {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Open Refine Settings") {
                        coordinator.isTryItPresented = false
                        coordinator.selectedMainTab = .refine
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Retry", action: requestRefineWithConsentCheck)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .padding(SmallDiffTokens.Spacing.cardPadding)
            .background(
                Color.orange.opacity(0.10),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
            )
        } else if let outcome {
            switch outcome {
            case .looksGood:
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Looks good")
                            .font(.headline)
                        Text(selectedStyle == .minimal
                             ? "Grammar and spelling look clean."
                             : "Already sounds natural.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selectedStyle == .minimal {
                        Button {
                            selectedStyle = .native
                            requestRefineWithConsentCheck()
                        } label: {
                            Label("Try Native", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(SmallDiffTokens.Spacing.cardPadding)
                .background(
                    Color.green.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                        .strokeBorder(Color.green.opacity(0.26), lineWidth: 1)
                )

            case .refined(_, let revised, let segments):
                let editCount = DiffAttributedText.logicalEditCount(segments: segments)

                VStack(alignment: .leading, spacing: 10) {
                    ScrollView {
                        EditorialDiffView(
                            outcome: outcome,
                            showDiff: showDiff,
                            style: selectedStyle,
                            fontSize: 13.5
                        )
                        .textSelection(.enabled)
                        .padding(SmallDiffTokens.Spacing.wellPadding)
                    }
                    .frame(minHeight: 74, maxHeight: 148)
                    .background(
                        Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.insetWell, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                    )

                    HStack(spacing: 8) {
                        Button {
                            showDiff.toggle()
                        } label: {
                            Label(showDiff ? "Clean" : "Diff", systemImage: showDiff ? "doc.text" : "text.badge.checkmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if isDraftEditedSinceRefine {
                            Text("Draft changed — refine again to replace.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if outcome.isFullSentenceRewrite {
                            Text("Rewrite")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        } else if editCount > 0 {
                            Text("\(editCount) \(editCount == 1 ? "edit" : "edits")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button("Cancel") {
                            self.outcome = nil
                            self.refinedSourceText = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Replace") {
                            guard !isDraftEditedSinceRefine else { return }
                            previousTextBeforeReplace = draftText
                            draftText = revised
                            self.outcome = nil
                            self.refinedSourceText = nil
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isDraftEditedSinceRefine)
                    }
                }
                .padding(SmallDiffTokens.Spacing.cardPadding)
                .background(
                    Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.card, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
        }
    }

    private func requestRefineWithConsentCheck() {
        let text = draftText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        coordinator.configManager.reloadFromStorage()
        let config = coordinator.configManager.activeConfig
        if config.provider.requiresNetworkEndpoint {
            do {
                let url = try config.validatedURL()
                if EndpointTrust.requiresExternalConsent(for: url),
                   let originKey = EndpointTrust.normalizedOrigin(for: url),
                   !coordinator.configManager.hasConsented(toOrigin: originKey) {
                    cancelInFlight()
                    outcome = nil
                    errorMessage = nil
                    pendingExternalConsent = (destination: config.displayDestination, originKey: originKey)
                    return
                }
            } catch let error as RefineError {
                cancelInFlight()
                outcome = nil
                pendingExternalConsent = nil
                errorMessage = error.userMessage
                return
            } catch {
                cancelInFlight()
                outcome = nil
                pendingExternalConsent = nil
                errorMessage = error.localizedDescription
                return
            }
        }

        pendingExternalConsent = nil
        runRefine()
    }

    private func runRefine() {
        cancelInFlight()
        let text = draftText
        let style = selectedStyle
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let requestID = UUID()
        activeRequestID = requestID
        isLoading = true
        outcome = nil
        errorMessage = nil
        refinedSourceText = nil
        latencyMs = nil

        let started = Date()
        inFlightTask = Task {
            do {
                let result = try await coordinator.refineTextDirectly(text, style: style)
                await MainActor.run {
                    guard activeRequestID == requestID else { return }
                    activeRequestID = nil
                    inFlightTask = nil
                    isLoading = false
                    outcome = result
                    refinedSourceText = text
                    latencyMs = max(1, Int(Date().timeIntervalSince(started) * 1000))
                }
            } catch let error as RefineError {
                await MainActor.run {
                    guard activeRequestID == requestID else { return }
                    activeRequestID = nil
                    inFlightTask = nil
                    isLoading = false
                    if error != .cancelled {
                        errorMessage = error.userMessage
                    }
                }
            } catch {
                await MainActor.run {
                    guard activeRequestID == requestID else { return }
                    activeRequestID = nil
                    inFlightTask = nil
                    isLoading = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func cancelInFlight() {
        activeRequestID = nil
        inFlightTask?.cancel()
        inFlightTask = nil
        isLoading = false
    }
}
