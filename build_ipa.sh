#!/bin/bash
# 在 Mac 上运行，生成 GateTrade.ipa（供全能签安装）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$ROOT/GateTrade.xcodeproj"
SCHEME="GateTrade"
ARCHIVE="$ROOT/build/GateTrade.xcarchive"
EXPORT_DIR="$ROOT/build/ipa"
IPA_OUT="$ROOT/GateTrade.ipa"

echo "==> 清理旧构建"
rm -rf "$ROOT/build"
mkdir -p "$ROOT/build"

echo "==> Archive (需 Mac + Xcode)"
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -archivePath "$ARCHIVE" \
  -destination "generic/platform=iOS" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_ALLOWED=NO \
  archive

echo "==> 导出 .app"
APP_PATH="$EXPORT_DIR/Payload/GateTrade.app"
mkdir -p "$EXPORT_DIR/Payload"
cp -R "$ARCHIVE/Products/Applications/GateTrade.app" "$APP_PATH"

echo "==> 打包 IPA"
(cd "$EXPORT_DIR" && zip -qr "$IPA_OUT" Payload)

echo "完成: $IPA_OUT"
echo "将 IPA 传到 iPhone，用全能签导入并用自己的证书签名安装。"
