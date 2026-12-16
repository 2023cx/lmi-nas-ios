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
    -project LMINAS.xcodeproj \
    -scheme LMINAS \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -archivePath build/LMINAS.xcarchive \
    archive \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    DEVELOPMENT_TEAM="" \
    | tail -25

echo "==> 打包 IPA"
APP="build/LMINAS.xcarchive/Products/Applications/LMINAS.app"
if [ ! -d "$APP" ]; then
    echo "没找到 LMINAS.app，归档产物："
    ls -R build/LMINAS.xcarchive/Products || true
    exit 1
fi
rm -rf build/Payload build/LMINAS-unsigned.ipa
mkdir -p build/Payload
cp -R "$APP" build/Payload/
codesign --force --deep --sign - build/Payload/LMINAS.app || \
    echo "adhoc 签名失败，继续打包（Sideloadly / AltStore 会重新签）"
(cd build && zip -qry LMINAS-unsigned.ipa Payload)

ls -lh build/LMINAS-unsigned.ipa
shasum -a 256 build/LMINAS-unsigned.ipa
echo "完成：ios/build/LMINAS-unsigned.ipa"
