#!/usr/bin/env bash
set -euo pipefail

REPO="${SMALLDIFF_REPO:-zhuang42/SmallDiff}"
TAG="${SMALLDIFF_TAG:-mac-beta}"
ASSET="SmallDiff-macOS-beta.zip"
INSTALL_DIR="/Applications"
APP_NAME="SmallDiff.app"
APP_PATH="${INSTALL_DIR}/${APP_NAME}"
BUNDLE_ID="com.smalldiff.mac"
TMP_DIR="$(mktemp -d)"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

ARCH="$(uname -m)"
OS_VERSION="$(sw_vers -productVersion)"
OS_MAJOR="${OS_VERSION%%.*}"

echo "==> Detected macOS ${OS_VERSION} (${ARCH})"
if [[ "$ARCH" != "arm64" ]]; then
  echo "Warning: SmallDiff beta builds currently target Apple Silicon (arm64). Your Mac reports ${ARCH}." >&2
fi
if [[ "$OS_MAJOR" -lt 14 ]]; then
  echo "Error: SmallDiff requires macOS 14.0 or later (detected ${OS_VERSION})." >&2
  exit 1
fi

IS_UPGRADE=0
if [[ -d "${APP_PATH}" ]]; then
  IS_UPGRADE=1
fi

echo "==> Downloading latest SmallDiff macOS beta (${REPO}@${TAG})..."
DOWNLOAD_URL="https://github.com/${REPO}/releases/download/${TAG}/${ASSET}"
curl -fsSL "$DOWNLOAD_URL" -o "${TMP_DIR}/${ASSET}"

echo "==> Stopping running SmallDiff (if any)..."
pkill -x SmallDiff >/dev/null 2>&1 || true
sleep 0.3

echo "==> Extracting ${APP_NAME}..."
ditto -x -k "${TMP_DIR}/${ASSET}" "${TMP_DIR}/extracted"

if [[ ! -d "${TMP_DIR}/extracted/${APP_NAME}" ]]; then
  echo "Error: ${APP_NAME} not found inside ${ASSET}" >&2
  exit 1
fi

echo "==> Installing to ${APP_PATH}..."
rm -rf "${APP_PATH}"
ditto "${TMP_DIR}/extracted/${APP_NAME}" "${APP_PATH}"

echo "==> Clearing quarantine attributes..."
xattr -cr "${APP_PATH}" 2>/dev/null || true

# If the user already has a stable local code-signing certificate (Apple Development / Developer ID / SmallDiff Local),
# sign locally so macOS TCC Accessibility permissions persist across every future beta update automatically.
LOCAL_IDENTITY="${SMALLDIFF_SIGN_IDENTITY:-}"
if [[ -z "$LOCAL_IDENTITY" ]]; then
  LOCAL_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(SmallDiff[^"]*\|Developer ID Application:[^"]*\|Apple Development:[^"]*\)".*/\1/p' | head -n 1 || true)"
fi

if [[ -n "$LOCAL_IDENTITY" ]]; then
  echo "==> Re-signing with stable local identity: ${LOCAL_IDENTITY}"
  codesign --force --deep --sign "$LOCAL_IDENTITY" "${APP_PATH}"
else
  # Ad-hoc builds get a new cdhash on every update; clear any stale TCC row so macOS never shows
  # a deceptive blue Accessibility toggle that still rejects the updated binary.
  if [[ "$IS_UPGRADE" -eq 1 ]]; then
    echo "==> Clearing stale ad-hoc Accessibility entry for ${BUNDLE_ID}..."
    tccutil reset Accessibility "${BUNDLE_ID}" >/dev/null 2>&1 || true
  fi
fi

echo "==> Verifying signature..."
codesign --verify --deep --strict "${APP_PATH}"

echo "==> Launching SmallDiff..."
open -a "${APP_PATH}"

sleep 1.5
if pgrep -x SmallDiff >/dev/null 2>&1; then
  PID="$(pgrep -x SmallDiff | head -n 1)"
  echo ""
  echo "Done! SmallDiff is running (PID ${PID})."
  echo "• Look for the SmallDiff icon in your menu bar (or press Option+Shift+R after selecting text)."
  echo "• If a MacBook notch hides crowded menu bar icons, open SmallDiff from Spotlight or /Applications to bring up its Control Center."
  if [[ -z "$LOCAL_IDENTITY" && "$IS_UPGRADE" -eq 1 ]]; then
    echo "• Because this beta is ad-hoc signed, click 'Enable Accessibility' once in SmallDiff to re-approve the updated build."
  fi
else
  echo ""
  echo "Warning: SmallDiff did not stay running after launch. Running diagnostic smoke test..." >&2
  "${APP_PATH}/Contents/MacOS/SmallDiff" --smoke-test || true
  exit 1
fi
