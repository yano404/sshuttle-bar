#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$SCRIPT_DIR/sshuttle_bar.swift"
APP_NAME="sshuttle bar"
APP_DIR="$SCRIPT_DIR/$APP_NAME.app"
BUNDLE_ID="com.user.sshuttle-bar"
BINARY="$APP_DIR/Contents/MacOS/$APP_NAME"

echo "🔨 ビルド中..."

mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

swiftc "$SRC" \
    -framework Cocoa \
    -framework Foundation \
    -o "$BINARY"

# --- アイコン生成 ---
echo "🎨 アイコンを生成中..."

ICONSET_DIR="/tmp/sshuttle_icon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

# Swiftの小さなヘルパーでPNG生成（osascriptより確実）
ICON_GEN_SRC="/tmp/gen_icon.swift"
cat > "$ICON_GEN_SRC" << 'SWIFTEOF'
import AppKit

let emoji = "🔗"
let iconsetDir = CommandLine.arguments[1]
let sizes = [16, 32, 64, 128, 256, 512, 1024]

for size in sizes {
    for scale in [1, 2] {
        let px = size * scale
        let filename: String
        if scale == 1 {
            filename = "icon_\(size)x\(size).png"
        } else {
            filename = "icon_\(size)x\(size)@2x.png"
        }
        let filepath = "\(iconsetDir)/\(filename)"

        let image = NSImage(size: NSSize(width: px, height: px))
        image.lockFocus()

        let font = NSFont(name: "AppleColorEmoji", size: CGFloat(px) * 0.80)
                   ?? NSFont.systemFont(ofSize: CGFloat(px) * 0.80)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let str = NSAttributedString(string: emoji, attributes: attrs)
        let strSize = str.size()
        let x = (CGFloat(px) - strSize.width) / 2
        let y = (CGFloat(px) - strSize.height) / 2
        str.draw(at: NSPoint(x: x, y: y))

        image.unlockFocus()

        if let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: filepath))
            print("✓ \(filename)")
        }
    }
}
SWIFTEOF

swiftc "$ICON_GEN_SRC" -framework AppKit -o /tmp/gen_icon
/tmp/gen_icon "$ICONSET_DIR"

iconutil --convert icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR" /tmp/gen_icon "$ICON_GEN_SRC"
echo "✅ アイコン生成完了"

# Info.plist を生成
cat > "$APP_DIR/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>sshuttle bar</string>
    <key>CFBundleDisplayName</key>
    <string>sshuttle bar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleVersion</key>
    <string>1.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleSignature</key>
    <string>????</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
</dict>
</plist>
PLIST

# Finderのアイコンキャッシュをリセット
touch "$APP_DIR"
sudo find /private/var/folders -name "com.apple.dock.iconcache" -delete 2>/dev/null || true
killall Dock 2>/dev/null || true

echo "✅ ビルド完了: $APP_DIR"
echo ""

read -p "ログイン時に自動起動しますか？ [y/N]: " yn
if [[ "$yn" =~ ^[Yy]$ ]]; then
    osascript << APPLESCRIPT
tell application "System Events"
    make new login item at end of login items with properties {path:"$APP_DIR", hidden:false}
end tell
APPLESCRIPT
    echo "✅ ログイン項目に追加しました"
fi

echo ""
echo "🚀 起動します..."
open "$APP_DIR"
