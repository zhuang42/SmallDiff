import SwiftUI
import SmallDiffCore

/// Built-in interactive sandbox inside SmallDiff so users can immediately verify their active on-device
/// model (Apple Intelligence or Local Ollama) on the canonical PRD examples with live Diff, Replace, and Undo.
struct TryItPlaygroundView: View {
    let coordinator: SmallDiffMacCoordinator

    private struct Sample: Identifiable {
        let id = UUID()
        let label: String
        let text: String
    }

    private let samples: [Sample] = [
        Sample(label: "Spelling", text: "I’ll probally miss standup today."),
        Sample(label: "Code + Question", text: "Can you explain me why retry_count is 3?"),
        Sample(label: "Already Natural", text: "I might need another day.")
    ]

    @State private var draftText: String = "I’ll probally miss standup today."
    @State private var previousTextBeforeReplace: String?
    @State private var isLoading: Bool = false
    @State private var showDiff: Bool = false
    @State private var outcome: RefineOutcome?
    @State private var errorMessage: String?
    @State private var latencyMs: Int?
    @State private var inFlightTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Live Playground")
                        .font(.headline)
                    Spacer()
                    Text(coordinator.shortActiveModelLabel)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                Text("Test your active model right here before using SmallDiff in TextEdit or Chrome. Pick a sample or type your own English sentence:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                ForEach(samples) { sample in
                    Button(sample.label) {
                        cancelInFlight()
                        draftText = sample.text
                        previousTextBeforeReplace = nil
                        outcome = nil
                        errorMessage = nil
                        latencyMs = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                if let previous = previousTextBeforeReplace {
                    Button {
                        draftText = previous
                        previousTextBeforeReplace = nil
                    } label: {
                        Label("Undo Replace", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            TextEditor(text: $draftText)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 112)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )

            HStack {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                    Text("Refining with \(coordinator.shortActiveModelLabel)…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", action: cancelInFlight)
                        .buttonStyle(.bordered)
                } else {
                    if let latencyMs {
                        Text("Completed in \(latencyMs) ms")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        runRefine()
                    } label: {
                        HStack(spacing: 6) {
                            SmallDiffMarkView(size: 14, monochrome: true)
                            Text("Refine Text")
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
                        Text("Your text already reads naturally — no replacement needed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(14)
                .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.green.opacity(0.26), lineWidth: 1)
                )

            case .refined(_, let revised, let segments):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(showDiff ? "Word Diff" : "Refined Preview")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            showDiff.toggle()
                        } label: {
                            Label(showDiff ? "Preview" : "Diff", systemImage: showDiff ? "doc.text" : "text.badge.checkmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ScrollView {
                        Group {
                            if showDiff {
                                Text(DiffAttributedText.render(segments: segments))
                            } else {
                                Text(revised)
                            }
                        }
                        .font(.system(size: 14))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .frame(maxHeight: 110)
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
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        isLoading = true
        outcome = nil
        errorMessage = nil
        showDiff = false
        latencyMs = nil

        let started = Date()
        inFlightTask = Task {
            do {
                let result = try await coordinator.refineTextDirectly(text)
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
