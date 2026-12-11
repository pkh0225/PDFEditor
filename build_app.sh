#!/bin/bash
# PDFEditor.app 번들을 빌드합니다.  사용법: ./build_app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/PDFEditor.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/PDFEditor" "$APP/Contents/MacOS/PDFEditor"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# 앱 아이콘: Resources/AppIcon.icns가 없으면 make_icon.swift로 생성한다.
if [ ! -f Resources/AppIcon.icns ]; then
    ICON_TMP="$(mktemp -d)"
    swift Resources/make_icon.swift "$ICON_TMP"
    iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o Resources/AppIcon.icns
    rm -rf "$ICON_TMP"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep --sign - "$APP"

echo "빌드 완료: $(pwd)/$APP"
