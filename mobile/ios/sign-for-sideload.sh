#!/bin/bash
# Usage: sign-for-sideload.sh <Runner.app>
#
# `flutter build ios --no-codesign` leaves the app without its entitlements, and SideStore only grants what it can read
# from the binary: without this the app group is missing and the widget has nothing to show. This is an ad-hoc signature,
# no account and no certificate; the sideloading tool replaces it with the owner's.
set -euo pipefail
app="$1"
here="$(cd "$(dirname "$0")" && pwd)"
find "$app" -name '*.framework' -type d -prune -print0 | while IFS= read -r -d '' f; do codesign --force --sign - "$f"; done
find "$app" -name '*.dylib' -type f -print0 | while IFS= read -r -d '' f; do codesign --force --sign - "$f"; done
codesign --force --sign - --entitlements "$here/ManiacsWidgets/ManiacsWidgets.entitlements" "$app/PlugIns/ManiacsWidgets.appex"
codesign --force --sign - --entitlements "$here/Runner/Runner.entitlements" "$app"
for b in "$app/PlugIns/ManiacsWidgets.appex" "$app"; do
  codesign -d --entitlements - --xml "$b" 2>/dev/null | grep -q application-groups || { echo "no app group in $b" >&2; exit 1; }
done
codesign --verify --deep "$app"
