#!/bin/bash
# 打包给别人用：编译 + 自检 + 签名，然后做成 dist/GestureKit-<版本>.dmg
# 内容：GestureKit.app、「应用程序」快捷方式、安装与使用说明.html。不含本机的配置、记录、截图和密码。
set -euo pipefail
cd "$(dirname "$0")/.."

./build.sh

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" GestureKit.app/Contents/Info.plist)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
DMG="dist/GestureKit-$VERSION.dmg"

echo "==> 准备安装盘内容"
ditto GestureKit.app "$STAGE/GestureKit.app"
ln -s /Applications "$STAGE/Applications"
cp "packaging/安装与使用说明.html" "$STAGE/安装与使用说明.html"
xattr -cr "$STAGE"

echo "==> 校验签名与最低系统"
codesign --verify --deep --strict "$STAGE/GestureKit.app"
otool -l "$STAGE/GestureKit.app/Contents/MacOS/GestureKit" | grep -q "minos 27.0"

echo "==> 生成 $DMG"
mkdir -p dist
rm -f "$DMG"
hdiutil create -volname "GestureKit $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
echo "完成: $DMG（$(du -h "$DMG" | cut -f1)）"
