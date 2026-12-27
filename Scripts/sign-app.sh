#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Sign nested code before the helper and app.
set -euo pipefail
if [ "$#" -ne 2 ]; then
    echo "Usage: bash Scripts/sign-app.sh 'Developer ID Application: name (TEAM)' build/Release" >&2
    exit 2
fi
sign_identity="$1"
sign_products="$2"
sign_root="$(cd "$(dirname "$0")/.." && pwd)"
sign_app="$sign_products/ReYogaSMC.app"
sign_helper="$sign_app/Contents/Library/LoginItems/ReYogaSMCHelper.app"
if [ ! -d "$sign_helper" ]; then
    echo 'The app or embedded login helper is missing. Build BuildAll first.' >&2
    exit 1
fi
sign_entitlements="$(mktemp -t ReYogaEntitlements.XXXXXXXX)"
trap 'rm -f "$sign_entitlements"' EXIT
plutil -convert xml1 -o "$sign_entitlements" "$sign_root/ReYogaSMCApp/ReYogaSMCApp.entitlements"
# Ad-hoc development signatures omit timestamps; distribution identities enable hardened runtime and timestamps.
sign_options=(--timestamp=none)
if [ "$sign_identity" != "-" ]; then sign_options=(--options runtime --timestamp); fi
while IFS= read -r -d '' library; do
    codesign --force "${sign_options[@]}" --sign "$sign_identity" "$library"
done < <(find "$sign_app" -depth -type f -name '*.dylib' -print0)
codesign --force "${sign_options[@]}" --sign "$sign_identity" \
    "$sign_app/Contents/Library/LaunchServices/org.reyoga.ReYogaSMC.FanAuthorization" \
    "$sign_app/Contents/Library/LaunchServices/org.reyoga.ReYogaSMC.UpdateInstaller"
codesign --force "${sign_options[@]}" --sign "$sign_identity" "$sign_helper"
codesign --force "${sign_options[@]}" --entitlements "$sign_entitlements" --sign "$sign_identity" "$sign_app"
codesign --verify --deep --strict --verbose=2 "$sign_app"
echo 'App signature verified.'
