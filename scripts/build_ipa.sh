#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "正在通过 Homebrew 安装 xcodegen..."
  brew install xcodegen
fi

echo "1/3 生成 Xcode 工程..."
xcodegen generate

echo "2/3 编译 iOS Release 包（未签名）..."
rm -rf build
xcodebuild build \
  -project ScheduleStats.xcodeproj \
  -scheme ScheduleStats \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES

echo "3/3 打包 ScheduleStats-unsigned.ipa..."
mkdir -p build/Payload
cp -r build/DerivedData/Build/Products/Release-iphoneos/ScheduleStats.app build/Payload/
(cd build && zip -r -y ScheduleStats-unsigned.ipa Payload)

echo "✅ 打包完成：$(pwd)/build/ScheduleStats-unsigned.ipa"
