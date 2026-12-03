#!/bin/bash
# 编译 CodeExplain：生成 CLI 二进制 + CodeExplain.app（读剪贴板不需要系统权限，签名只为能正常启动）
set -e
cd "$(dirname "$0")"
APP="CodeExplain.app"
mkdir -p bin notebook
[ -f keys.txt ] || { cp keys.example.txt keys.txt; chmod 600 keys.txt; }
swiftc -O -o bin/code-explain src/CodeExplain.swift
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp bin/code-explain "$APP/Contents/MacOS/code-explain"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>CodeExplain</string>
  <key>CFBundleDisplayName</key><string>代码讲解助手</string>
  <key>CFBundleIdentifier</key><string>local.codeexplain</string>
  <key>CFBundleExecutable</key><string>code-explain</string>
  <key>CFBundleVersion</key><string>1.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# 读剪贴板不需要系统权限，ad-hoc 签名即可（用钥匙串证书会弹授权框、卡住编译）
codesign --force --sign - "$APP" && codesign --force --sign - bin/code-explain
echo "已生成 $(pwd)/$APP"
