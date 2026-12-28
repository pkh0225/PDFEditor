#!/bin/bash
# PDFEditor.app 번들을 빌드하고 zip으로 압축한 뒤 /Applications 에도 설치합니다.
# 사용법: ./build_app.sh [debug|release]      (설치를 건너뛰려면 INSTALL=0 ./build_app.sh)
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
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
codesign --force --deep --sign - "$APP"

echo "빌드 완료: $(pwd)/$APP"

# 릴리즈에 올릴 zip을 앱과 같은 버전으로 새로 만든다. (ditto는 서명과 파일 속성을 보존한다)
ZIP="build/PDFEditor.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "압축 완료: $(pwd)/$ZIP"

# /Applications 에 복사 (실행 중이면 먼저 종료)
if [ "${INSTALL:-1}" = "1" ]; then
    DEST="/Applications/PDFEditor.app"
    if pgrep -x PDFEditor > /dev/null; then
        pkill -x PDFEditor || true
        sleep 1
    fi
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    echo "설치 완료: $DEST"
fi
