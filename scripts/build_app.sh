#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="DeskPortal"
DIST_DIR="${PROJECT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"

cd "${PROJECT_DIR}"
echo "Building ${APP_NAME} (release)..."
swift build -c release

BIN_PATH="${PROJECT_DIR}/.build/release/${APP_NAME}"
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

if [ -f "${PROJECT_DIR}/Resources/AppIcon.icns" ]; then
    cp "${PROJECT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>DeskPortal</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.DeskPortal</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>DeskPortal</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>DeskPortal needs Screen Recording permission to capture selected regions and pin screenshots.</string>
</dict>
</plist>
EOF

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
    SIGN_ID="${CODESIGN_IDENTITY}"
elif security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"DeskPortal Local Dev"'; then
    SIGN_ID="DeskPortal Local Dev"
else
    SIGN_ID="-"
fi

echo "Signing ${APP_NAME}.app with identity: ${SIGN_ID}"
codesign --force --deep --sign "${SIGN_ID}" "${APP_BUNDLE}"

echo "Built successfully: ${APP_BUNDLE}"

if [ "${1:-}" = "--install" ]; then
    echo "Installing to /Applications/${APP_NAME}.app..."
    pkill -x "${APP_NAME}" || true
    sleep 0.4
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "${APP_BUNDLE}" "/Applications/${APP_NAME}.app"
    touch "/Applications/${APP_NAME}.app"
    sleep 0.4
    open "/Applications/${APP_NAME}.app"
    echo "Installed and launched /Applications/${APP_NAME}.app"
fi
