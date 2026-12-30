#!/bin/bash
set -euo pipefail

echo "=== Runner ==="
uname -a
echo "=== Available Xcode ==="
ls -d /Applications/Xcode*.app 2>/dev/null || true
XCODE_APP=""
for p in /Applications/Xcode-16.4.0.app /Applications/Xcode-16.4.app /Applications/Xcode-15.2.app; do
  if [ -d "$p" ]; then XCODE_APP="$p"; break; fi
done
if [ -z "$XCODE_APP" ]; then
  XCODE_APP="$(ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -n 1 || true)"
fi
if [ -n "$XCODE_APP" ]; then
  export DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
  echo "Using Xcode at: $XCODE_APP"
fi
xcodebuild -version
xcrun simctl list runtimes || true

xcodebuild \
  -project GateTrade.xcodeproj \
  -scheme GateTrade \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath build/DerivedData \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

APP_PATH="$(find build/DerivedData -name 'GateTrade.app' -type d | head -n 1)"
if [ -z "$APP_PATH" ]; then
  echo "GateTrade.app not found"
  find build -maxdepth 8 -type d || true
  exit 1
fi
echo "Using app: $APP_PATH"
rm -rf build/Payload GateTrade.ipa
mkdir -p build/Payload
cp -R "$APP_PATH" build/Payload/
(cd build && zip -qr ../GateTrade.ipa Payload)
ls -lh GateTrade.ipa
