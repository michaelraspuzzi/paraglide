#!/bin/zsh
# Installs Paraglide, or updates it. The app itself walks you through the rest.
#   curl -fsSL https://raw.githubusercontent.com/michaelraspuzzi/paraglide/main/install.sh | zsh
# or, in a copy of this repository: ./install.sh
set -e
say() { print -P "%F{173}●%f $1" }
stop() { print -P "%F{173}●%f $1"; exit 1 }

(( $(sw_vers -productVersion | cut -d. -f1) >= 26 )) || stop "Paraglide needs macOS 26 or later. This Mac has $(sw_vers -productVersion)."
if ! xcode-select -p >/dev/null 2>&1; then
  xcode-select --install 2>/dev/null || true
  stop "Paraglide is built on your Mac, which needs Apple's command line tools. Click Install in the window that just opened, then run this again."
fi
SDK=$(xcrun --show-sdk-version 2>/dev/null || echo 0)
(( ${SDK%%.*} >= 26 )) || stop "Your Xcode or command line tools are too old (macOS $SDK SDK). Update them in System Settings > General > Software Update, then run this again."

# Run from a copy of the repository, or fetch one.
HERE=${${(%):-%x}:A:h}
if [[ ! -f $HERE/Package.swift || ! -f $HERE/sign.sh ]]; then
  HERE=$HOME/.paraglide
  if [[ -d $HERE/.git ]]; then say "Getting the newest version"; git -C "$HERE" pull -q --ff-only
  else say "Getting Paraglide"; git clone -q --depth 1 https://github.com/michaelraspuzzi/paraglide.git "$HERE"; fi
fi
cd "$HERE"

export ID=${ID:-com.local.paraglide}
# Stays where it already is, so the Dock and macOS keep finding it.
if [[ -z $APP ]]; then
  APP=/Applications/Paraglide.app
  [[ ! -d $APP && -d build/Paraglide.app ]] && APP=$PWD/build/Paraglide.app
  [[ -d $APP || -w /Applications ]] || APP=$HOME/Applications/Paraglide.app
fi
who() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^.*designated => //p' }
WAS=; [[ -d $APP ]] && WAS=$(who "$APP")

say "Building it on this Mac. The first time takes a minute or two"
APP=.build/app/Paraglide.app ./build.sh >/dev/null || stop "The build failed. Run ./build.sh to see why."
NOW=$(who .build/app/Paraglide.app)

# Only the copy in that place, and only now that the new one is ready.
pkill -f "^$APP/Contents/MacOS/Paraglide" 2>/dev/null && sleep 1
mkdir -p "$(dirname "$APP")"; rm -rf "$APP.old"; [[ -d $APP ]] && mv "$APP" "$APP.old"
ditto .build/app/Paraglide.app "$APP" || { rm -rf "$APP"; [[ -d $APP.old ]] && mv "$APP.old" "$APP"; stop "Could not write to $APP." }
rm -rf "$APP.old" .build/app
if [[ $WAS != $NOW ]]; then
  # Permissions given to a differently signed copy look switched on and do nothing.
  tccutil reset All "$ID" >/dev/null 2>&1 || true
  [[ -n $WAS ]] && say "This version is signed in a way that lasts, so macOS asks for permissions one last time"
fi
[[ -n $NO_OPEN ]] && { say "Ready: $APP"; exit 0 }
open "$APP"
say "Paraglide is open. It takes you through the rest."
