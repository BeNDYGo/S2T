#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/app"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/S2T.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
SCRATCH_DIR="${S2T_SWIFT_SCRATCH:-$APP_DIR/.build}"

if [[ ! -f "$APP_DIR/Vendor/libtinyasr.a" ]]; then
    echo "Error: $APP_DIR/Vendor/libtinyasr.a not found. Run scripts/rebuild-tinyasr.sh first." >&2
    exit 1
fi

echo "==> Building S2T release binary (Swift + TinyASR)..."
cd "$APP_DIR"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
# SwiftPM can put the deployment target in both version fields of LC_BUILD_VERSION.
# Keep macOS 14 compatibility while opting in to the installed SDK's SwiftUI behavior.
swift build -c release --scratch-path "$SCRATCH_DIR" \
    -Xswiftc -file-prefix-map -Xswiftc "$ROOT_DIR=/src/S2T" \
    -Xswiftc -debug-prefix-map -Xswiftc "$HOME=/home/build" \
    -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VERSION"

BIN_PATH="$SCRATCH_DIR/release/S2T"
if [[ ! -x "$BIN_PATH" ]]; then
    BIN_PATH="$(find "$SCRATCH_DIR" -type f -name S2T -perm +111 | head -n 1 || true)"
fi
if [[ -z "$BIN_PATH" || ! -x "$BIN_PATH" ]]; then
    echo "Error: compiled S2T binary not found under $SCRATCH_DIR" >&2
    exit 1
fi

echo "==> Assembling S2T.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/S2T"
chmod +x "$MACOS_DIR/S2T"
strip -S "$MACOS_DIR/S2T"

# The packaged app resolves these via Bundle.main. SwiftPM provides Bundle.module for tests.
cp "$APP_DIR/Sources/S2TCore/Resources/silero_vad.onnx" "$RESOURCES_DIR/"
cp "$APP_DIR/Sources/S2TCore/Resources/tinypar.tpar" "$RESOURCES_DIR/"
cp "$APP_DIR/Sources/S2TCore/Resources/silero.py" "$RESOURCES_DIR/"
cp "$APP_DIR/Sources/S2TCore/Resources/install-silero.sh" "$RESOURCES_DIR/"

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleExecutable</key>
    <string>S2T</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.bendygo.S2T</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>S2T</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAccessibilityUsageDescription</key>
    <string>S2T использует Универсальный доступ для вставки текста в активное поле и отмены диктовки клавишей Esc.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>S2T использует микрофон для локального распознавания вашей речи в текст через TinyASR.</string>
</dict>
</plist>
PLIST

echo "==> Generating AppIcon.icns..."
ICONSET_DIR="/tmp/S2T.iconset"
BASE_PNG="/tmp/S2T_1024.png"
rm -rf "$ICONSET_DIR" "$BASE_PNG"
mkdir -p "$ICONSET_DIR"

swift -module-cache-path "${CLANG_MODULE_CACHE_PATH:-/tmp/s2t-clang-cache}" - "$BASE_PNG" <<'SWIFT'
import AppKit

let outputPath = CommandLine.arguments[1]
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: 1024,
    pixelsHigh: 1024,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
    fatalError("Failed to create bitmap context")
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx

let rect = NSRect(x: 0, y: 0, width: 1024, height: 1024)
let bgPath = NSBezierPath(roundedRect: rect.insetBy(dx: 48, dy: 48), xRadius: 210, yRadius: 210)
let gradient = NSGradient(colors: [
    NSColor(calibratedWhite: 0.14, alpha: 1.0),
    NSColor(calibratedWhite: 0.22, alpha: 1.0)
])!
gradient.draw(in: bgPath, angle: 90)

NSColor(calibratedWhite: 1.0, alpha: 0.12).setStroke()
bgPath.lineWidth = 6
bgPath.stroke()

let heights: [CGFloat] = [180, 360, 540, 410, 600, 420, 240]
let barWidth: CGFloat = 54
let spacing: CGFloat = 34
let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * spacing
let startX = (1024 - totalWidth) / 2

NSColor(calibratedWhite: 0.96, alpha: 1.0).setFill()
for (idx, h) in heights.enumerated() {
    let x = startX + CGFloat(idx) * (barWidth + spacing)
    let y = (1024 - h) / 2
    let barRect = NSRect(x: x, y: y, width: barWidth, height: h)
    let barPath = NSBezierPath(roundedRect: barRect, xRadius: barWidth / 2, yRadius: barWidth / 2)
    barPath.fill()
}

NSGraphicsContext.restoreGraphicsState()

if let png = rep.representation(using: .png, properties: [:]) {
    try png.write(to: URL(fileURLWithPath: outputPath))
}
SWIFT

sips -z 320 320 "$BASE_PNG" --out "$DIST_DIR/S2T-icon.png" >/dev/null
sips -z 32 32     "$BASE_PNG" --out "$ICONSET_DIR/ic11.png" >/dev/null
sips -z 64 64     "$BASE_PNG" --out "$ICONSET_DIR/ic12.png" >/dev/null
sips -z 128 128   "$BASE_PNG" --out "$ICONSET_DIR/ic07.png" >/dev/null
sips -z 256 256   "$BASE_PNG" --out "$ICONSET_DIR/ic08.png" >/dev/null
sips -z 512 512   "$BASE_PNG" --out "$ICONSET_DIR/ic09.png" >/dev/null
cp "$BASE_PNG"                      "$ICONSET_DIR/ic10.png"

python3 - "$ICONSET_DIR" "$RESOURCES_DIR/AppIcon.icns" <<'PY'
import pathlib, struct, sys

iconset_dir = pathlib.Path(sys.argv[1])
out_path = pathlib.Path(sys.argv[2])
chunks = []
for ostype in (b"ic11", b"ic12", b"ic07", b"ic08", b"ic09", b"ic10"):
    data = (iconset_dir / f"{ostype.decode()}.png").read_bytes()
    chunks.append(ostype + struct.pack(">I", 8 + len(data)) + data)
body = b"".join(chunks)
out_path.write_bytes(b"icns" + struct.pack(">I", 8 + len(body)) + body)
PY
rm -rf "$ICONSET_DIR" "$BASE_PNG"

echo "==> Code signing S2T.app..."
SIGN_IDENTITY="${S2T_CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/S2T Local|Apple Development/ {print $2; exit}' || true)"
fi
if [[ -n "$SIGN_IDENTITY" ]]; then
    echo "    Using signing identity: $SIGN_IDENTITY"
    codesign --force --deep --sign "$SIGN_IDENTITY" --identifier io.github.bendygo.S2T "$APP_BUNDLE"
else
    echo "    Using ad-hoc signing (note: macOS Accessibility must be re-granted after rebuilds unless a local cert is used)"
    codesign --force --deep --sign - --identifier io.github.bendygo.S2T "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"
