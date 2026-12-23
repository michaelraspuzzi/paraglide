#!/bin/zsh
# sign.sh APP: signs with a certificate that lives only on this Mac, made on first use.
#
# macOS ties permissions to who signed an app. With no certificate at all, every build counts as a new app and all
# permissions are lost. This one never leaves its folder, is not trusted for anything, and your own keychains and their
# settings are not touched: codesign is given a home of its own to look in.
set -e
HERE=${0:A:h}
DIR=${SIGN_DIR:-$HOME/Library/Application Support/Paraglide/signing}
NAME="Paraglide on this Mac" ID=${ID:-com.local.paraglide}
mkdir -p "$DIR/home/Library/Preferences" "$DIR/home/Library/Keychains"; chmod 700 "$DIR"
KC="$DIR/signing.keychain-db" PASS="$DIR/password"
apart() { HOME="$DIR/home" CFFIXED_USER_HOME="$DIR/home" "$@" }

if [[ ! -s $KC || ! -s $PASS ]]; then
  T=$(mktemp -d "$DIR/new.XXXXXX"); trap 'rm -rf "$T"' EXIT
  (umask 077; /usr/bin/openssl rand -hex 24 > "$T/password")
  P=$(<"$T/password")
  print -r -- "[req]
distinguished_name=d
x509_extensions=x
prompt=no
[d]
CN=$NAME
[x]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning" > "$T/c.cnf"
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$T/c.cnf" -keyout "$T/key.pem" -out "$T/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$T/key.pem" -in "$T/cert.pem" -out "$T/id.p12" -passout "file:$T/password" -name "$NAME"
  apart security create-keychain -p "$P" "$T/k.keychain-db"
  apart security set-keychain-settings "$T/k.keychain-db"
  apart security import "$T/id.p12" -k "$T/k.keychain-db" -P "$P" -T /usr/bin/codesign >/dev/null
  apart security set-key-partition-list -S apple-tool:,apple: -s -k "$P" "$T/k.keychain-db" >/dev/null 2>&1
  mv "$T/k.keychain-db" "$KC"; mv "$T/password" "$PASS"
fi
apart security list-keychains -d user -s "$KC"
apart security unlock-keychain -p "$(<$PASS)" "$KC"
HASH=$(apart security find-identity -p codesigning "$KC" | awk '/Paraglide/{print $2; exit}')
apart codesign --force --keychain "$KC" --options runtime --entitlements "$HERE/Paraglide.entitlements" --identifier "$ID" --sign "$HASH" "$1" 2>&1 | grep -v "replacing existing" || true
codesign --verify --strict "$1"
# Without the hardened runtime, any other program could load its code into Paraglide and use its permissions.
codesign -dv "$1" 2>&1 | grep -q "flags=.*runtime" || { echo "Not protected by the hardened runtime. Do not use this build."; exit 1 }
