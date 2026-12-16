#!/usr/bin/env bash
set -euo pipefail

# Archive and upload SmallDiffiOS (including embedded SmallDiffKeyboard) to TestFlight.
#
# Required:
#   TEAM_ID        Your 10-character Apple Developer Team ID (Apple Developer Program membership)
#
# Optional:
#   BUNDLE_PREFIX  Unique reverse-DNS prefix for your App Store Connect account
#                  (default: com.smalldiff -> app com.smalldiff.ios, keyboard com.smalldiff.ios.keyboard,
#                   App Group group.com.smalldiff.shared)
#   BUILD_NUMBER   Strictly increasing CFBundleVersion (default: UTC YYYYMMDDHHMM)
#   ASC_KEY_PATH   Path to App Store Connect AuthKey_XXXXXXXXXX.p8 (optional; if omitted, uses Xcode's signed-in Apple ID)
#   ASC_KEY_ID     App Store Connect API Key ID (required when ASC_KEY_PATH is set)
#   ASC_ISSUER_ID  App Store Connect Issuer UUID (required when ASC_KEY_PATH is set)
#   EXPORT_ONLY    Set to 1 to export .ipa locally without uploading to App Store Connect

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APPLE_DIR="${REPO_ROOT}/Apple"

TEAM_ID="${TEAM_ID:-}"
BUNDLE_PREFIX="${BUNDLE_PREFIX:-com.smalldiff}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"
ASC_KEY_PATH="${ASC_KEY_PATH:-}"
ASC_KEY_ID="${ASC_KEY_ID:-}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-}"
EXPORT_ONLY="${EXPORT_ONLY:-0}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: TestFlight archive & upload must run on macOS with Xcode installed." >&2
  exit 1
fi

if [[ -z "${TEAM_ID}" ]]; then
  cat >&2 <<'EOF'
Error: TEAM_ID is required.

Usage:
  TEAM_ID=YOUR10CHARID BUNDLE_PREFIX=com.yourname.smalldiff ./scripts/upload-ios-testflight.sh

Prerequisites (one-time in Apple Developer / App Store Connect):
  1. Paid Apple Developer Program membership + Xcode signed in (Xcode -> Settings -> Accounts).
  2. Create an App record in App Store Connect matching "${BUNDLE_PREFIX}.ios".
  3. Enable App Group "group.${BUNDLE_PREFIX}.shared" on both "${BUNDLE_PREFIX}.ios"
     and "${BUNDLE_PREFIX}.ios.keyboard" (Xcode automatic signing can register them automatically).
EOF
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Error: xcodegen not found. Install it with: brew install xcodegen" >&2
  exit 1
fi

APP_BUNDLE_ID="${BUNDLE_PREFIX}.ios"
KEYBOARD_BUNDLE_ID="${BUNDLE_PREFIX}.ios.keyboard"
APP_GROUP_ID="group.${BUNDLE_PREFIX}.shared"

TMP_DIR="$(mktemp -d)"
ARCHIVE_PATH="${TMP_DIR}/SmallDiffiOS.xcarchive"
EXPORT_DIR="${TMP_DIR}/export"
EXPORT_OPTIONS_PLIST="${TMP_DIR}/ExportOptions.plist"
SPEC_FILE="${APPLE_DIR}/project.testflight.yml"
TEMP_PROJ="${APPLE_DIR}/SmallDiffTestFlight.xcodeproj"
IOS_ENT="${APPLE_DIR}/SmallDiffiOS/SmallDiffiOS.testflight.entitlements"
KB_ENT="${APPLE_DIR}/SmallDiffKeyboard/SmallDiffKeyboard.testflight.entitlements"

cleanup() {
  rm -rf "${TMP_DIR}" "${SPEC_FILE}" "${TEMP_PROJ}" "${IOS_ENT}" "${KB_ENT}"
}
trap cleanup EXIT

echo "==> Configuring TestFlight build (Team: ${TEAM_ID}, App: ${APP_BUNDLE_ID}, App Group: ${APP_GROUP_ID}, Build: ${BUILD_NUMBER})"

cat > "${IOS_ENT}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.application-groups</key>
    <array>
        <string>${APP_GROUP_ID}</string>
    </array>
    <key>keychain-access-groups</key>
    <array>
        <string>\$(AppIdentifierPrefix)com.smalldiff.shared</string>
    </array>
</dict>
</plist>
EOF

cp "${IOS_ENT}" "${KB_ENT}"

python3 - "${APPLE_DIR}/project.yml" "${SPEC_FILE}" "${BUNDLE_PREFIX}" "${APP_BUNDLE_ID}" "${KEYBOARD_BUNDLE_ID}" "${APP_GROUP_ID}" "${TEAM_ID}" "${BUILD_NUMBER}" <<'PY'
import sys
src, dst, prefix, app_id, kb_id, app_group, team_id, build_num = sys.argv[1:]
text = open(src, "r", encoding="utf-8").read()
text = text.replace("name: SmallDiff", "name: SmallDiffTestFlight", 1)
text = text.replace("bundleIdPrefix: com.smalldiff", f"bundleIdPrefix: {prefix}", 1)
text = text.replace("PRODUCT_BUNDLE_IDENTIFIER: com.smalldiff.ios.keyboard", f"PRODUCT_BUNDLE_IDENTIFIER: {kb_id}", 1)
text = text.replace("PRODUCT_BUNDLE_IDENTIFIER: com.smalldiff.ios\n", f"PRODUCT_BUNDLE_IDENTIFIER: {app_id}\n", 1)
text = text.replace("SMALLDIFF_APP_GROUP_ID: group.com.smalldiff.shared", f"SMALLDIFF_APP_GROUP_ID: {app_group}")
text = text.replace("SmallDiffKeyboard/SmallDiffKeyboard.entitlements", "SmallDiffKeyboard/SmallDiffKeyboard.testflight.entitlements", 1)
text = text.replace("SmallDiffiOS/SmallDiffiOS.entitlements", "SmallDiffiOS/SmallDiffiOS.testflight.entitlements", 1)
text = text.replace('CURRENT_PROJECT_VERSION: "16"', f'CURRENT_PROJECT_VERSION: "{build_num}"')
text = text.replace(
    "        ENABLE_TESTABILITY: YES\n",
    f"        DEVELOPMENT_TEAM: {team_id}\n        CODE_SIGN_STYLE: Automatic\n        ENABLE_TESTABILITY: YES\n",
)
text = text.replace(
    "        SKIP_INSTALL: YES\n",
    f"        DEVELOPMENT_TEAM: {team_id}\n        CODE_SIGN_STYLE: Automatic\n        SKIP_INSTALL: YES\n",
)
open(dst, "w", encoding="utf-8").write(text)
PY

(
  cd "${APPLE_DIR}"
  xcodegen generate --spec "$(basename "${SPEC_FILE}")"
)

AUTH_ARGS=()
if [[ -n "${ASC_KEY_PATH}" ]]; then
  if [[ -z "${ASC_KEY_ID}" || -z "${ASC_ISSUER_ID}" ]]; then
    echo "Error: ASC_KEY_ID and ASC_ISSUER_ID must be set when ASC_KEY_PATH is provided." >&2
    exit 1
  fi
  AUTH_ARGS=(
    -authenticationKeyPath "${ASC_KEY_PATH}"
    -authenticationKeyID "${ASC_KEY_ID}"
    -authenticationKeyIssuerID "${ASC_ISSUER_ID}"
  )
fi

echo "==> Archiving SmallDiffiOS (Release, generic/platform=iOS)..."
xcodebuild archive \
  -project "${TEMP_PROJ}" \
  -scheme SmallDiffiOS \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "${ARCHIVE_PATH}" \
  -allowProvisioningUpdates \
  "${AUTH_ARGS[@]}"

DESTINATION="upload"
if [[ "${EXPORT_ONLY}" == "1" ]]; then
  DESTINATION="export"
fi

cat > "${EXPORT_OPTIONS_PLIST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>${DESTINATION}</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>teamID</key>
    <string>${TEAM_ID}</string>
    <key>stripSwiftSymbols</key>
    <true/>
    <key>uploadSymbols</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Running xcodebuild -exportArchive (destination=${DESTINATION})..."
xcodebuild -exportArchive \
  -archivePath "${ARCHIVE_PATH}" \
  -exportOptionsPlist "${EXPORT_OPTIONS_PLIST}" \
  -exportPath "${EXPORT_DIR}" \
  -allowProvisioningUpdates \
  "${AUTH_ARGS[@]}"

if [[ "${EXPORT_ONLY}" == "1" ]]; then
  OUT_DIR="${REPO_ROOT}/dist/ios"
  mkdir -p "${OUT_DIR}"
  cp -f "${EXPORT_DIR}"/*.ipa "${OUT_DIR}/"
  echo "==> Exported IPA to ${OUT_DIR}"
else
  echo ""
  echo "Done! Build ${BUILD_NUMBER} (${APP_BUNDLE_ID}) uploaded to App Store Connect."
  echo "Open App Store Connect -> TestFlight in ~5-10 minutes to install on your iPhone via the TestFlight app."
fi
