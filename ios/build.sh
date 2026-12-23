#!/bin/sh
# 在 macOS 上一条命令出未签名 IPA：./build.sh
# 需要：Xcode（含命令行工具）、XcodeGen（brew install xcodegen）
set -e
cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null 2>&1; then
    echo "缺少 XcodeGen，先执行： brew install xcodegen"
    exit 1
fi
if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "缺少 Xcode 命令行工具：sudo xcode-select -s /Applications/Xcode.app"
    exit 1
fi

echo "==> 生成工程"
xcodegen generate

echo "==> 归档（不签名）"
xcodebuild \
    -project PalNas.xcodeproj \
    -scheme PalNas \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -archivePath build/PalNas.xcarchive \
    archive \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    DEVELOPMENT_TEAM="" \
    | tail -25

echo "==> 打包 IPA"
APP="build/PalNas.xcarchive/Products/Applications/PalNas.app"
if [ ! -d "$APP" ]; then
    echo "没找到 PalNas.app，归档产物："
    ls -R build/PalNas.xcarchive/Products || true
    exit 1
fi
rm -rf build/Payload build/PalNas-unsigned.ipa
mkdir -p build/Payload
cp -R "$APP" build/Payload/
codesign --force --deep --sign - build/Payload/PalNas.app || \
    echo "adhoc 签名失败，继续打包（Sideloadly / AltStore 会重新签）"
(cd build && zip -qry PalNas-unsigned.ipa Payload)

ls -lh build/PalNas-unsigned.ipa
shasum -a 256 build/PalNas-unsigned.ipa
echo "完成：ios/build/PalNas-unsigned.ipa"
