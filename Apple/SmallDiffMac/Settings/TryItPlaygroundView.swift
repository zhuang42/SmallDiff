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

    @State private var draftText: String = "Please help me review this PR when you are convenient."
    @State private var selectedStyle: RefineStyle = .native
    @State private var previousTextBeforeReplace: String?
    @State private var isLoading: Bool = false
    @State private var showDiff: Bool = true
    @State private var outcome: RefineOutcome?
    @State private var errorMessage: String?
    @State private var latencyMs: Int?
    @State private var inFlightTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live Workbench")
                        .font(.headline)
                    Text("Compare Minimal grammar fixes vs Native English rewrites before using SmallDiff in other apps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(coordinator.shortActiveModelLabel)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.13), in: Capsule())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                ForEach(samples) { sample in
                    Button(sample.label) {
                        cancelInFlight()
                        draftText = sample.text
                        selectedStyle = sample.recommendedStyle
                        previousTextBeforeReplace = nil
                        outcome = nil
                        errorMessage = nil
                        latencyMs = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer(minLength: 4)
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

            TextEditor(text: $draftText)
                .font(.system(size: 13.5))
                .scrollContentBackground(.hidden)
                .padding(9)
                .frame(height: 92)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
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
                    Text(selectedStyle == .native ? "Rewriting…" : "Refining…")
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
                        runRefine()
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
            Spacer(minLength: 0)
        }
        .padding(20)
        .onDisappear {
            cancelInFlight()
        }
    }

    @ViewBuilder
    private var resultCard: some View {
        if let errorMessage {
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
                    Button("Open Model Settings") {
                        coordinator.selectedMainTab = .model
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Retry", action: runRefine)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .padding(12)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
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
                             : "Already sounds natural and idiomatic.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selectedStyle == .minimal {
                        Button("Try Native") {
                            selectedStyle = .native
                            runRefine()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(14)
                .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.green.opacity(0.26), lineWidth: 1)
                )

            case .refined(_, let revised, _):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(showDiff ? (outcome.isFullSentenceRewrite ? "Before / After" : "Word Diff") : "Clean Preview")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            showDiff.toggle()
                        } label: {
                            Label(showDiff ? "Clean" : "Diff", systemImage: showDiff ? "doc.text" : "text.badge.checkmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ScrollView {
                        EditorialDiffView(
                            outcome: outcome,
                            showDiff: showDiff,
                            style: selectedStyle,
                            fontSize: 13.5
                        )
                        .textSelection(.enabled)
                        .padding(9)
                    }
                    .frame(maxHeight: 120)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

                    HStack {
                        Spacer()
                        Button("Dismiss") {
                            self.outcome = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Replace") {
                            previousTextBeforeReplace = draftText
                            draftText = revised
                            self.outcome = nil
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                )
            }
        }
    }

    private func runRefine() {
        cancelInFlight()
        let text = draftText
        let style = selectedStyle
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        isLoading = true
        outcome = nil
        errorMessage = nil
        latencyMs = nil

        let started = Date()
        inFlightTask = Task {
            do {
                let result = try await coordinator.refineTextDirectly(text, style: style)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    isLoading = false
                    outcome = result
                    latencyMs = max(1, Int(Date().timeIntervalSince(started) * 1000))
                }
            } catch let error as RefineError {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    isLoading = false
                    if error != .cancelled {
                        errorMessage = error.userMessage
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    isLoading = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func cancelInFlight() {
        inFlightTask?.cancel()
        inFlightTask = nil
        isLoading = false
    }
}
