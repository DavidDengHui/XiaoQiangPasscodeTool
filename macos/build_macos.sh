#!/bin/bash
# ============================================================
#  XiaoQiang Passcode Tool — macOS 一键打包（.app + .dmg）
#  与 desktop-app/build_macos.sh 同一套路：
#   swiftc 原生编译 -> 组装 .app（Info.plist + icns + page.html）
#   -> ad-hoc 签名 -> hdiutil 生成含 Applications 快捷方式的 dmg
# ============================================================
set -e
cd "$(dirname "$0")"

APP=XiaoQiangPasscodeTool
VER=2.0.0
BID=com.local.xqpasscode
ARCH=$(uname -m)
DIST=dist
APPDIR="$DIST/$APP.app"

echo "[1/5] swiftc 编译（$ARCH）…"
mkdir -p "$DIST"
swiftc -O -target "$ARCH-apple-macosx12.0" \
  -framework Cocoa \
  -o "$DIST/xqtool" swift/main.swift

echo "[2/5] 组装 .app …"
rm -rf "$APPDIR"
mkdir -p "$APPDIR/Contents/MacOS" "$APPDIR/Contents/Resources"
mv "$DIST/xqtool" "$APPDIR/Contents/MacOS/$APP"
cp assets/AppIcon.icns "$APPDIR/Contents/Resources/AppIcon.icns"
cp assets/page.html   "$APPDIR/Contents/Resources/page.html"
printf 'APPL????' > "$APPDIR/Contents/PkgInfo"

cat > "$APPDIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>CFBundleName</key><string>XiaoQiang Passcode Tool</string>
 <key>CFBundleDisplayName</key><string>中枢取码页工具</string>
 <key>CFBundleIdentifier</key><string>$BID</string>
 <key>CFBundleVersion</key><string>$VER</string>
 <key>CFBundleShortVersionString</key><string>$VER</string>
 <key>CFBundlePackageType</key><string>APPL</string>
 <key>CFBundleExecutable</key><string>$APP</string>
 <key>CFBundleIconFile</key><string>AppIcon</string>
 <key>LSMinimumSystemVersion</key><string>12.0</string>
 <key>NSHighResolutionCapable</key><true/>
 <key>NSPrincipalClass</key><string>NSApplication</string>
 <key>NSHumanReadableCopyright</key><string>Local tool. Run only on routers you own.</string>
</dict></plist>
PLIST
plutil -lint "$APPDIR/Contents/Info.plist" >/dev/null

echo "[3/5] 清 quarantine 并 ad-hoc 签名…"
xattr -cr "$APPDIR"
codesign --force --deep --sign - "$APPDIR"
codesign --verify --verbose=1 "$APPDIR" 2>&1 | tail -2

echo "[4/5] 生成 dmg …"
rm -f "$APP-macos-$ARCH.dmg"
rm -rf /tmp/dmgroot_passcode && mkdir -p /tmp/dmgroot_passcode
cp -R "$APPDIR" /tmp/dmgroot_passcode/
ln -s /Applications /tmp/dmgroot_passcode/Applications
hdiutil create -quiet -volname "XiaoQiang Passcode Tool" -srcfolder /tmp/dmgroot_passcode \
      -format UDZO -o "$APP-macos-$ARCH.dmg"
rm -rf /tmp/dmgroot_passcode

echo "[5/5] 校验 …"
file "$APPDIR/Contents/MacOS/$APP"
hdiutil verify "$APP-macos-$ARCH.dmg" 2>&1 | tail -1
ls -la "$APP-macos-$ARCH.dmg" "$APPDIR/Contents/MacOS/$APP"
echo "完成。首次打开若被 Gatekeeper 拦：右键图标 -> 打开，或 xattr -dr com.apple.quarantine $APP.app"
