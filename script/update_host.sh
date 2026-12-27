#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/NearDeskHost.app"
if pgrep -fx "$app/Contents/MacOS/NearDeskHost" >/dev/null; then
  echo "Stop sharing and quit NearDeskHost before updating. The new build is ready at $1."
  exit 1
fi
umask 077
stage=$(mktemp -d .build/host-update.XXXXXXXX)
ditto "$1" "$stage/new.app"
codesign --verify --deep --strict "$stage/new.app"
if [[ -e "$app" ]]; then
  mv "$app" "$stage/NearDeskHost.app"
fi
if ! mv "$stage/new.app" "$app"; then
  if [[ -d "$stage/NearDeskHost.app" && ! -e "$app" ]]; then
    mv "$stage/NearDeskHost.app" "$app"
  fi
  exit 1
fi
codesign --verify --deep --strict "$app"
echo "Updated $app"
