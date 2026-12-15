---
description: Core SmallDiff engineering principles — always write the cleanest, latest, highest-quality implementation with zero legacy backwards-compatibility layers or brittle fallbacks, and prove every algorithmic or personalization claim with real checked-in eval datasets.
---

# SmallDiff Engineering Rules (Always On)

1. **Zero Backwards-Compatibility Baggage — Always Write the Latest, Optimal Code**
   - Do **NOT** keep dead code, legacy API adapters, compatibility shims, fallback engines, or `decodeIfPresent` migration scaffolding for obsolete schemas or older OS versions unless explicitly requested.
   - Target the latest platform APIs directly (macOS 26+ / iOS 26+, Apple `SpeechAnalyzer` + `DictationTranscriber`, clean synthesized `Codable` models, single clean code paths).
   - Delete superseded implementations outright instead of keeping them around "just in case".
   - Never add brittle silent fallbacks (e.g., hidden batch-HTTP fallback for streaming WebSocket, heuristic grammar post-rewriters, or legacy OS speech fallbacks). If something fails, surface the real error transparently.

2. **Experiment & Ablation First — Never Implement Unverified Intuitions**
   - Do **NOT** invent heuristics, additive boosts, or personalization rules based on intuition alone (e.g., assuming "boosting user corrections" or "boosting app affinity" must help) and jump straight into implementation.
   - **Always run real ablation experiments (additive + leave-one-out) on real public datasets FIRST**, verify which individual signals actually deliver measurable quality gain, ruthlessly drop any component that fails to earn its keep, and iterate on the eval before finalizing production code.
   - Check benchmark datasets into GitHub using **Git LFS** (`Evals/datasets/`) and execute the **actual production Swift implementation** (`swift run SmallDiffEval --vocab-eval`) in CI to prove concrete quality gain over baselines.

3. **Zero PII & Non-Regression Discipline**
   - Keep zero personal emails, local home paths, API tokens, or private keys in tracked files (`scripts/check-pii.sh`).
   - Keep `docs/specs/` (`PRD.md`, `ARCHITECTURE.md`, `INVARIANTS.md`) and `Tests/SmallDiffCoreTests/RegressionInvariantTests.swift` synchronized with the current clean implementation.
