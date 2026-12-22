#!/bin/zsh
# Puts the newest build in place and opens it. Without a working signing certificate, macOS ties permissions to one
# exact build, so the old ones are cleared here and asked for once more. Touches only Paraglide.
cd "$(dirname "$0")"
pkill -x Paraglide; sleep 1
./build.sh || exit 1
[[ -x build/Paraglide.app/Contents/MacOS/Paraglide ]] || exit 1
if codesign -dv build/Paraglide.app 2>&1 | grep -q "Signature=adhoc"; then
  tccutil reset All com.local.paraglide
  echo "Turn on Paraglide under Screen Recording and Accessibility, then quit and reopen it once."
fi
open build/Paraglide.app
