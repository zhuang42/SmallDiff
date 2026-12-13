#!/usr/bin/env bash
set -euo pipefail

# SmallDiff Mac Eval Runner
# Benchmarks Apple Intelligence (On-Device on macOS 26+) and any locally installed Ollama models
# on the 48-case SmallDiff benchmark (Minimal, Looks Good FPR, Certainty, Invariants, Anti-Chat, Chinglish->Native).

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DATASET="${DATASET:-$REPO_DIR/Evals/smalldiff_eval_v1.json}"
REPORT_MD="${REPORT_MD:-$REPO_DIR/smalldiff_eval_report.md}"
REPORT_JSON="${REPORT_JSON:-$REPO_DIR/smalldiff_eval_report.json}"

# Normalize scheme-less OLLAMA_HOST (e.g. 0.0.0.0:11434 -> http://127.0.0.1:11434)
RAW_OLLAMA="${OLLAMA_HOST:-http://127.0.0.1:11434}"
if [[ "$RAW_OLLAMA" != *"://"* ]]; then
  RAW_OLLAMA="http://$RAW_OLLAMA"
fi
RAW_OLLAMA="${RAW_OLLAMA/http:\/\/0.0.0.0/http:\/\/127.0.0.1}"
OLLAMA_URL="${RAW_OLLAMA%/}"

TARGETS=()
EXTRA_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --limit|--timeout|--dataset|--output|--json-output|--ollama-url|--openai-url|--api-key)
      EXTRA_ARGS+=("$1" "${2:-}")
      shift 2
      ;;
    --dry-run)
      EXTRA_ARGS+=("$1")
      shift
      ;;
    --target)
      TARGETS+=("--target" "${2:-}")
      shift 2
      ;;
    *)
      TARGETS+=("--target" "$1")
      shift
      ;;
  esac
done

if [[ ${#TARGETS[@]} -eq 0 ]]; then
  # Auto-include Apple Intelligence on macOS 26+
  MACOS_MAJOR="$(sw_vers -productVersion 2>/dev/null | cut -d. -f1 || echo 0)"
  if [[ "$MACOS_MAJOR" -ge 26 ]]; then
    TARGETS+=("--target" "apple")
  fi

  # Auto-discover preferred local Ollama models if Ollama is running
  if TAGS_JSON="$(curl -fsS --max-time 2 "$OLLAMA_URL/api/tags" 2>/dev/null)"; then
    INSTALLED="$(printf '%s' "$TAGS_JSON" | python3 -c 'import json, sys; d=json.load(sys.stdin); print("\n".join(m["name"] for m in d.get("models", [])))' 2>/dev/null || true)"
    MATCHED_OLLAMA=0
    for preferred in "gemma4:e4b" "qwen3.5:9b" "qwen3:8b" "llama3.2:3b"; do
      if echo "$INSTALLED" | grep -Fxq "$preferred"; then
        TARGETS+=("--target" "ollama:$preferred")
        MATCHED_OLLAMA=1
      fi
    done
    # If none of the preferred names matched, benchmark the first installed Ollama model
    if [[ "$MATCHED_OLLAMA" -eq 0 ]] && [[ -n "$INSTALLED" ]]; then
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
  --json-output "$REPORT_JSON" \
  "${EXTRA_ARGS[@]}"

echo ""
echo "Report saved to:"
echo "  Markdown: $REPORT_MD"
echo "  JSON:     $REPORT_JSON"
