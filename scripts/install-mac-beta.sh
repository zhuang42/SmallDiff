#!/usr/bin/env bash
set -euo pipefail

REPO="${SMALLDIFF_REPO:-zhuang42/SmallDiff}"
TAG="${SMALLDIFF_TAG:-mac-beta}"
ASSET="SmallDiff-macOS-beta.zip"
INSTALL_DIR="/Applications"
APP_NAME="SmallDiff.app"
TMP_DIR="$(mktemp -d)"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "==> Downloading latest SmallDiff macOS beta (${REPO}@${TAG})..."
DOWNLOAD_URL="https://github.com/${REPO}/releases/download/${TAG}/${ASSET}"
curl -fsSL "$DOWNLOAD_URL" -o "${TMP_DIR}/${ASSET}"

echo "==> Stopping running SmallDiff (if any)..."
pkill -x SmallDiff >/dev/null 2>&1 || true

echo "==> Extracting ${APP_NAME}..."
ditto -x -k "${TMP_DIR}/${ASSET}" "${TMP_DIR}/extracted"

if [[ ! -d "${TMP_DIR}/extracted/${APP_NAME}" ]]; then
  echo "Error: ${APP_NAME} not found inside ${ASSET}" >&2
  exit 1
fi

echo "==> Installing to ${INSTALL_DIR}/${APP_NAME}..."
rm -rf "${INSTALL_DIR}/${APP_NAME}"
ditto "${TMP_DIR}/extracted/${APP_NAME}" "${INSTALL_DIR}/${APP_NAME}"

echo "==> Clearing quarantine attribute for unsigned beta..."
xattr -dr com.apple.quarantine "${INSTALL_DIR}/${APP_NAME}" 2>/dev/null || true

echo "==> Launching SmallDiff..."
open "${INSTALL_DIR}/${APP_NAME}"

echo ""
echo "Done! SmallDiff is now running in your menu bar."
echo "Note: Because beta builds are ad-hoc signed, if macOS Accessibility stops detecting selections after an update,"
echo "remove and re-enable SmallDiff under System Settings > Privacy & Security > Accessibility (or run: tccutil reset Accessibility com.smalldiff.mac)."
