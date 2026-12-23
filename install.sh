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
# Stays where it already is, except in a folder macOS guards: from there, even dragging the app into
# System Settings makes macOS ask about that folder. Moved, not copied, so a Dock icon follows it.
MOVE=
if [[ -z $APP ]]; then
  APP=/Applications/Paraglide.app; [[ -w /Applications ]] || APP=$HOME/Applications/Paraglide.app
  if [[ ! -d $APP && -d build/Paraglide.app ]]; then
    case $PWD in
      $HOME/(Documents|Desktop|Downloads)(|/*)) MOVE=$PWD/build/Paraglide.app ;;
      *) APP=$PWD/build/Paraglide.app ;;
    esac
  fi
fi
who() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^.*designated => //p' }
OLD=${MOVE:-$APP}; WAS=; [[ -d $OLD ]] && WAS=$(who "$OLD")

say "Building it on this Mac. The first time takes a minute or two"
APP=.build/app/Paraglide.app ./build.sh >/dev/null || stop "The build failed. Run ./build.sh to see why."
NOW=$(who .build/app/Paraglide.app)

# Only the copy in that place, and only now that the new one is ready.
pkill -f "^$OLD/Contents/MacOS/Paraglide" 2>/dev/null && sleep 1
mkdir -p "$(dirname "$APP")"
[[ -z $MOVE ]] || mv "$MOVE" "$APP" || stop "Could not move Paraglide to $APP."
[[ -z $MOVE ]] || say "Moved Paraglide to $APP"
# The folder itself stays the same one, only what is in it is new.
mkdir -p "$APP"; rm -rf "$APP/Contents.old"; [[ -d $APP/Contents ]] && mv "$APP/Contents" "$APP/Contents.old"
ditto .build/app/Paraglide.app/Contents "$APP/Contents" || { rm -rf "$APP/Contents"; [[ -d $APP/Contents.old ]] && mv "$APP/Contents.old" "$APP/Contents"; stop "Could not write to $APP." }
rm -rf "$APP/Contents.old" .build/app; touch "$APP"
if [[ $WAS != $NOW ]]; then
  # Permissions given to a differently signed copy look switched on and do nothing.
  tccutil reset All "$ID" >/dev/null 2>&1 || true
  [[ -n $WAS ]] && say "This version is signed in a way that lasts, so macOS asks for permissions one last time"
fi
[[ -n $NO_OPEN ]] && { say "Ready: $APP"; exit 0 }
# Not from this folder: the app would inherit it, and macOS would ask about Documents or Downloads.
(cd / && env -u PWD -u OLDPWD open "$APP")
say "Paraglide is open. It takes you through the rest."
