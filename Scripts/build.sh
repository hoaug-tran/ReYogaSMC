#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Build one configuration as a standard user without requiring sudo.
set -euo pipefail
configuration="${1:-Release}"
case "$configuration" in Debug | Release) ;; *)
    echo 'Usage: bash Scripts/build.sh [Debug|Release]' >&2; exit 2
    ;;
esac
root="$(cd "$(dirname "$0")/.." && pwd)"

if [ "${EUID:-$(id -u)}" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
    if [ -L "$root/build" ]; then
        chown -h "$SUDO_USER" "$root/build" 2>/dev/null || true
    elif [ -d "$root/build" ]; then
        chown -R -P "$SUDO_USER" "$root/build" 2>/dev/null || true
    fi
    exec sudo -u "$SUDO_USER" bash "$0" "$@"
fi

# BUILD_DIR owns products/source manifests; DERIVED_DATA_PATH and OBJROOT_PATH may isolate intermediates.
build_dir="${BUILD_DIR:-$root/build}"
if [ -e "$build_dir" ] && [ ! -w "$build_dir" ]; then
    echo "Error: $build_dir is not writable by $(id -un). Run: sudo chown -R $(id -un) \"$build_dir\"" >&2
    exit 1
fi

derived_data="${DERIVED_DATA_PATH:-$build_dir/DerivedData}"
obj_root="${OBJROOT_PATH:-$build_dir/Intermediates}"

mkdir -p "$build_dir"

cd "$root"
# Embed the configured update-verification key and prerelease identity; snapshot source before Xcode reads it.
# The manifest names the source of finished products, so it is absent until the build and signing succeed.
update_public_key="${REYOGA_UPDATE_PUBLIC_KEY:-$(sed -n 's/^REYOGA_UPDATE_PUBLIC_KEY = //p' "$root/ReYogaSMCApp/Update.xcconfig")}"
prerelease_tag="${REYOGA_PRERELEASE_TAG:-}"
source_manifest="$build_dir/$configuration-source.json"
pending_manifest="$source_manifest.pending"
rm -f "$source_manifest"
trap 'rm -f "$pending_manifest"' EXIT
python3 Scripts/release.py snapshot --snapshot "$pending_manifest"
xcodebuild -project ReYogaSMC.xcodeproj \
    -scheme BuildAll \
    -configuration "$configuration" \
    CODE_SIGNING_ALLOWED=NO \
    REYOGA_UPDATE_PUBLIC_KEY="$update_public_key" \
    REYOGA_PRERELEASE_TAG="$prerelease_tag" \
    -derivedDataPath "$derived_data" \
    SYMROOT="$build_dir" \
    OBJROOT="$obj_root" \
    build

bash "$root/Scripts/sign-app.sh" - "$build_dir/$configuration"
mv -f "$pending_manifest" "$source_manifest"

echo "Built $configuration products in: $build_dir/$configuration"
