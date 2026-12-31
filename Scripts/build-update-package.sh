#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Export an authenticated update payload. No installation is performed here.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
products="${1:?Release products directory is required}"
destination="${2:?Output directory is required}"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$products/ReYogaSMC.app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
prerelease=$(/usr/libexec/PlistBuddy -c 'Print ReYogaPrereleaseTag' "$products/ReYogaSMC.app/Contents/Info.plist" 2>/dev/null || true)
if [ -n "$prerelease" ]; then
    echo "Signed updates carry stable releases only; this build is $version-$prerelease" >&2; exit 2
fi
/usr/bin/codesign --verify --deep --strict "$products/ReYogaSMC.app"
mkdir -p "$destination"
work=$(mktemp -d "${TMPDIR:-/tmp}/ReYogaPackage.XXXXXXXX")
[[ "$work" == */ReYogaPackage.* ]] || exit 2
trap 'rm -rf "$work"' EXIT
# The archive has one ReYogaSMC-Update root containing the paired app, kext and payload.json.
# payload.json hashes those exact copied bundles; this script neither signs the manifest nor installs code.
payload="$work/ReYogaSMC-Update"
mkdir -p "$payload" "$work/metadata"
/usr/bin/ditto "$products/ReYogaSMC.app" "$payload/ReYogaSMC.app"
/usr/bin/ditto "$products/ReYogaSMC.kext" "$payload/ReYogaSMC.kext"
cp "$root/Scripts/update-package.swift" "$work/metadata/main.swift"
xcrun swiftc -O "$root/ReYogaSMCApp/Preferences/Services/UpdateTransaction.swift" \
    "$root/ReYogaSMCApp/Preferences/Services/UpdateManifest.swift" "$root/ReYogaSMCApp/Shared/LocalizedKey.swift" "$root/ReYogaSMCApp/Shared/SupportError.swift" \
    "$work/metadata/main.swift" -o "$work/metadata/create"
"$work/metadata/create" "$payload" "$version"
/usr/bin/ditto -c -k --norsrc --keepParent "$payload" "$destination/ReYogaSMC-Update-$version.zip"
printf '%s\n' 'Sign update.json with Scripts/sign-update.swift before publishing.'
