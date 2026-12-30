#!/bin/bash
set -euo pipefail

echo "=== Runner ==="
uname -a
xcodebuild -version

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
