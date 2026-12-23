#!/bin/zsh
# Builds and signs Paraglide.app. A real signing identity keeps macOS permissions across rebuilds.
set -e
cd "$(dirname "$0")"
swift build -c release --product Paraglide 2>&1 | grep -E "error|warning: unused|Compiling|Build" | tail -${LINES_OUT:-15}
APP=${APP:-build/Paraglide.app}
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp Resources/AppIcon.icns $APP/Contents/Resources/AppIcon.icns
rm -f $APP/Contents/MacOS/Paraglide   # a fresh file, so a running copy is never overwritten in place
cp .build/release/Paraglide $APP/Contents/MacOS/Paraglide
cat > $APP/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.local.paraglide</string><key>CFBundleName</key><string>Paraglide</string><key>CFBundleExecutable</key><string>Paraglide</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>0.20.1</string><key>CFBundleVersion</key><string>21</string>
<key>LSMinimumSystemVersion</key><string>26.0</string><key>CFBundleIconFile</key><string>AppIcon</string><key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Paraglide listens while you hold Control-Space. Speech is turned into text on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Turns what you say into text on this Mac.</string>
<key>NSScreenCaptureUsageDescription</key><string>Paraglide looks at the screen while it works on a task you gave it.</string>
</dict></plist>
P
# Try every certificate: one with a damaged key fails, and a newer one next to it may work.
SIGNED=; for ID in $(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID/{print $2}'); do
  WHY=$(codesign --force --options runtime --entitlements Paraglide.entitlements --sign "$ID" $APP 2>&1) && { SIGNED=1; break }
done
if [[ -n $SIGNED ]]; then echo "built $APP, signed: permissions survive rebuilds"
else
  codesign --force --options runtime --entitlements Paraglide.entitlements --sign - $APP 2>/dev/null
  echo "built $APP with a temporary signature. It works, but macOS forgets its permissions at the next rebuild."
  echo "Signing failed: ${${WHY##*: }:-no signing certificate found}"
  [[ -n $ID ]] && echo "The signing key in your keychain is damaged. To fix it for good: Xcode > Settings > Accounts > Manage Certificates > + > Apple Development."
fi
# Without the hardened runtime, any other program could load its code into Paraglide and use its permissions.
codesign -dv $APP 2>&1 | grep -q "flags=.*runtime" || { echo "Not protected by the hardened runtime. Do not use this build."; exit 1 }
exit 0
