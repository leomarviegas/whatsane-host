#!/usr/bin/env bash
# Builds dist/<app>-host-<version>.pkg: unsigned, per-user, with the speech model inside.
#   scripts/build-host-pkg.sh --extension-id <id> [--extension-id <id> …] [--models <dir>]
# APP_NAME, HOST_NAME and PKG_ID can be overridden to build a test copy that installs beside the real one;
# start that copy with WHATSANE_CONFIG set to its own host.json.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SRC="$ROOT/native-host/installer"
APP_NAME="${APP_NAME:-WhatsANE}"
HOST_NAME="${HOST_NAME:-com.whatsane.host}"
PKG_ID="${PKG_ID:-com.whatsane.host.pkg}"
MODEL="openai_whisper-large-v3-v20240930_turbo_632MB"
MODELS="$HOME/Library/Application Support/WhatsANE/models"
IDS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --extension-id) IDS+=("${2:?}"); shift 2 ;;
    --models) MODELS="${2:?}"; shift 2 ;;
    *) sed -n '2,5p' "$0" >&2; exit 64 ;;
  esac
done
[ "${#IDS[@]}" -gt 0 ] || { echo "Give at least one --extension-id." >&2; exit 64; }
for id in "${IDS[@]}"; do
  [[ "$id" =~ ^[a-p]{32}$ ]] || { echo "Extension id must be 32 letters a-p: $id" >&2; exit 64; }
done

for name in "$APP_NAME" "$HOST_NAME" "$PKG_ID"; do
  [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Use only letters, digits, dot, dash and underscore: $name" >&2; exit 64; }
done

swift build -c release --package-path "$ROOT/native-host"
BUILT="$(swift build -c release --package-path "$ROOT/native-host" --show-bin-path)/whatsane-host"
VERSION="$("$BUILT" --version)"
[ "$(lipo -archs "$BUILT")" = "arm64" ] || { echo "Build on an Apple silicon Mac." >&2; exit 1; }

mkdir -p "$ROOT/dist"
WORK="$(mktemp -d "$ROOT/dist/.pkg.XXXXXX")"
trap 'rm -r "$WORK"' EXIT
mkdir -p "$WORK/payload/bin" "$WORK/scripts" "$WORK/resources"

fill() {
  sed -e "s/@APP_NAME@/$APP_NAME/g" -e "s/@HOST_NAME@/$HOST_NAME/g" -e "s/@PKG_ID@/$PKG_ID/g" \
      -e "s/@MODEL@/$MODEL/g" -e "s/@VERSION@/$VERSION/g" -e "s/@EXTENSION_IDS@/${IDS[*]}/g" "$1" > "$2"
}
# Only the pinned files enter the package, and their content is checked after the copy.
while read -r _ file; do
  mkdir -p "$WORK/payload/models/$(dirname "$file")"
  cp -c "$MODELS/$file" "$WORK/payload/models/$file" 2>/dev/null || cp "$MODELS/$file" "$WORK/payload/models/$file"
done < "$SRC/model.sha256"
( cd "$WORK/payload/models" && shasum -a 256 --quiet -c "$SRC/model.sha256" )

install -m 0755 "$BUILT" "$WORK/payload/bin/whatsane-host"
strip -S -x "$WORK/payload/bin/whatsane-host"
codesign --force --sign - --identifier whatsane-host "$WORK/payload/bin/whatsane-host"
if LC_ALL=C grep -aq "$HOME" "$WORK/payload/bin/whatsane-host"; then
  echo "The program contains this Mac's home path; not packaging it." >&2; exit 1
fi
cp -R "$SRC/licenses" "$WORK/payload/licenses"
fill "$SRC/uninstall.command" "$WORK/payload/uninstall.command"
fill "$SRC/postinstall" "$WORK/scripts/postinstall"
fill "$SRC/distribution.xml" "$WORK/distribution.xml"
chmod 0755 "$WORK/payload/uninstall.command" "$WORK/scripts/postinstall"
cp -R "$SRC/resources/." "$WORK/resources/"
xattr -cr "$WORK/payload"

pkgbuild --quiet --root "$WORK/payload" --scripts "$WORK/scripts" --identifier "$PKG_ID" --version "$VERSION" \
  --install-location "/Library/Application Support/$APP_NAME" "$WORK/host.pkg"
PKG="$ROOT/dist/$APP_NAME-host-$VERSION.pkg"
rm -f "$PKG" "$PKG.sha256"
productbuild --quiet --distribution "$WORK/distribution.xml" --package-path "$WORK" --resources "$WORK/resources" "$PKG"
( cd "$ROOT/dist" && shasum -a 256 "$(basename "$PKG")" | tee "$(basename "$PKG").sha256" )
