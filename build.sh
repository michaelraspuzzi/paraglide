#!/bin/zsh
# Builds and signs Paraglide.app into .build/app. `./install.sh` puts it in place and opens it.
set -e
cd "$(dirname "$0")"
ID=${ID:-com.local.paraglide} APP=${APP:-.build/app/Paraglide.app}
swift build -c release --product Paraglide 2>&1 | { grep -E "error:|warning: unused" || true }
(( ${pipestatus[1]} == 0 )) || { echo "The build failed."; exit 1 }
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build/release/Paraglide "$APP/Contents/MacOS/Paraglide"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string><key>CFBundleName</key><string>Paraglide</string><key>CFBundleExecutable</key><string>Paraglide</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>0.22</string><key>CFBundleVersion</key><string>22</string>
<key>LSMinimumSystemVersion</key><string>26.0</string><key>CFBundleIconFile</key><string>AppIcon</string><key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Paraglide listens while you hold Control-Space. Speech is turned into text on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Turns what you say into text on this Mac.</string>
<key>NSScreenCaptureUsageDescription</key><string>Paraglide looks at the screen while it works on a task you gave it.</string>
</dict></plist>
P
ID=$ID ./sign.sh "$APP"
echo "built $APP"
