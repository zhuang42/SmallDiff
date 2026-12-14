#!/usr/bin/env bash
set -euo pipefail

# INV-14: Fail CI if tracked repository files contain PII, local home paths, or real secrets.
python3 - <<'PY'
import os
import re
import subprocess
import sys

BINARY_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".icns", ".car", ".zip", ".pdf", ".wav", ".m4a", ".mp3"}
SKIP_FILES = {"scripts/check-pii.sh"}

PATTERNS = [
    ("Local home path", re.compile(r"(?:/Users/|/home/)[A-Za-z0-9._-]+/")),
    ("Real Google API key", re.compile(r"\bAIza[0-9A-Za-z_-]{25,}\b")),
    ("Real OpenAI/Anthropic key", re.compile(r"\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{24,}\b")),
    ("Real GitHub token", re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b")),
    ("Real Slack token", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{15,}\b")),
    ("Private key block", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("SSN pattern", re.compile(r"\b\d{3}-\d{2}-\d{4}\b")),
]

EMAIL_RE = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
ASSET_SCALE_RE = re.compile(r"^[123]x\.(?:png|jpe?g|webp|pdf|svg)$", re.IGNORECASE)
ALLOWED_EMAIL_DOMAINS = {"example.com", "example.org", "example.net", "users.noreply.github.com"}

files = subprocess.check_output(["git", "ls-files"], text=True).splitlines()
# Also include untracked non-ignored files during local pre-commit checks.
untracked = subprocess.check_output(
    ["git", "ls-files", "--others", "--exclude-standard"], text=True
).splitlines()
all_files = sorted(set(files + untracked))

violations = []
for path in all_files:
    if path in SKIP_FILES or not os.path.isfile(path):
        continue
    _, ext = os.path.splitext(path.lower())
    if ext in BINARY_EXTS:
        continue
    try:
        with open(path, "r", encoding="utf-8") as fh:
            lines = fh.readlines()
    except (UnicodeDecodeError, OSError):
        continue

    for idx, line in enumerate(lines, start=1):
        for label, rx in PATTERNS:
            if rx.search(line):
                violations.append(f"{path}:{idx}: [{label}] {line.strip()[:120]}")
        for match in EMAIL_RE.finditer(line):
            email = match.group(0)
            domain = email.rsplit("@", 1)[-1].lower()
            if domain not in ALLOWED_EMAIL_DOMAINS and not ASSET_SCALE_RE.match(domain):
                violations.append(f"{path}:{idx}: [Email address] {email}")

if violations:
    print("ERROR: INV-14 PII / secret scan failed:", file=sys.stderr)
    for v in violations:
        print(f"  - {v}", file=sys.stderr)
    sys.exit(1)

print(f"INV-14 PII & secret check passed ({len(all_files)} files scanned, 0 violations).")
PY
