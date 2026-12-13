#!/usr/bin/env bash
set -euo pipefail

# SmallDiff Mac Eval Runner
# Benchmarks Apple Intelligence (On-Device on macOS 26+) and any locally installed Ollama models
# on the 48-case SmallDiff v1 benchmark (Minimal, Looks Good FPR, Certainty, Invariants, Anti-Chat, Chinglish->Native).

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DATASET="${DATASET:-$REPO_DIR/Evals/smalldiff_eval_v1.json}"
REPORT_MD="${REPORT_MD:-$REPO_DIR/smalldiff_eval_report.md}"
REPORT_JSON="${REPORT_JSON:-$REPO_DIR/smalldiff_eval_report.json}"
OLLAMA_URL="${OLLAMA_HOST:-http://127.0.0.1:11434}"

TARGETS=()

if [[ $# -gt 0 ]]; then
  for arg in "$@"; do
    TARGETS+=("--target" "$arg")
  done
else
  # Auto-include Apple Intelligence on macOS 26+
  MACOS_MAJOR="$(sw_vers -productVersion 2>/dev/null | cut -d. -f1 || echo 0)"
  if [[ "$MACOS_MAJOR" -ge 26 ]]; then
    TARGETS+=("--target" "apple")
  fi

  # Auto-discover preferred local Ollama models if Ollama is running
  if curl -fsS --max-time 2 "$OLLAMA_URL/api/tags" >/tmp/smalldiff_ollama_tags.json 2>/dev/null; then
    INSTALLED="$(python3 -c 'import json; d=json.load(open("/tmp/smalldiff_ollama_tags.json")); print("\n".join(m["name"] for m in d.get("models", [])))' 2>/dev/null || true)"
    for preferred in "gemma4:e4b" "qwen3.5:9b" "qwen3:8b" "llama3.2:3b"; do
      if echo "$INSTALLED" | grep -Fxq "$preferred"; then
        TARGETS+=("--target" "ollama:$preferred")
      fi
    done
    # If none of the preferred names matched, benchmark the first installed Ollama model
    if [[ ${#TARGETS[@]} -le 2 ]] && [[ -n "$INSTALLED" ]]; then
      FIRST_MODEL="$(echo "$INSTALLED" | head -n 1)"
      if [[ -n "$FIRST_MODEL" ]]; then
        TARGETS+=("--target" "ollama:$FIRST_MODEL")
      fi
    fi
  fi
fi

if [[ ${#TARGETS[@]} -eq 0 ]]; then
  echo "No targets detected. Pass explicit targets, e.g.:"
  echo "  $0 apple ollama:gemma4:e4b"
  echo "  OPENAI_API_KEY=... $0 openai:gpt-4.1-mini"
  exit 1
fi

echo "==> Running SmallDiffEval against: ${TARGETS[*]}"
cd "$REPO_DIR"
swift run -c release SmallDiffEval \
  --dataset "$DATASET" \
  --ollama-url "$OLLAMA_URL" \
  "${TARGETS[@]}" \
  --output "$REPORT_MD" \
  --json-output "$REPORT_JSON"

echo ""
echo "Report saved to:"
echo "  Markdown: $REPORT_MD"
echo "  JSON:     $REPORT_JSON"
