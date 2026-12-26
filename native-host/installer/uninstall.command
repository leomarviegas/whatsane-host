#!/bin/bash
# Removes what the installer added for this user. Safe to run again; other models and files stay.
set -euo pipefail
APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SUPPORT="$(dirname "$APP_DIR")"
if [ "$(basename "$APP_DIR")" != "@APP_NAME@" ] || [ "$(basename "$SUPPORT")" != "Application Support" ]; then
  echo "Not an installed copy, nothing removed: $APP_DIR" >&2; exit 1
fi
for browser in "Google/Chrome" "Microsoft Edge"; do
  manifest="$SUPPORT/$browser/NativeMessagingHosts/@HOST_NAME@.json"
  # Another copy may have registered the same name since; leave that one alone.
  if grep -qF "$APP_DIR/bin/whatsane-host" "$manifest" 2>/dev/null; then rm -f "$manifest"; fi
done
cd /
rm -rf "$APP_DIR/bin" "$APP_DIR/licenses" \
  "$APP_DIR/models/models/argmaxinc/whisperkit-coreml/@MODEL@" \
  "$APP_DIR/models/models/openai/whisper-large-v3"
rm -f "$APP_DIR/host.json"
[ ! -d "$APP_DIR/models" ] || find "$APP_DIR/models" -depth -type d -empty -delete
pkgutil --volume "$HOME" --forget "@PKG_ID@" >/dev/null 2>&1 || true
rm -f "$APP_DIR/uninstall.command"
rmdir "$APP_DIR" 2>/dev/null || echo "Kept other files in $APP_DIR"
echo "@APP_NAME@ removed / removido."
