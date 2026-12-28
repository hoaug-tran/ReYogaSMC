#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Build the privileged update executable for the supported Intel/macOS 11 deployment target.
# Signing is owned by build-fan-helper.sh/sign-app.sh; this script only compiles the requested output.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:?Output executable is required}"
mkdir -p "$(dirname "$output")"
xcrun swiftc -O -swift-version 5 -target x86_64-apple-macos11.0 \
    "$root/ReYogaSMCApp/Shared/LocalizedKey.swift" \
    "$root/ReYogaSMCApp/Shared/SupportError.swift" \
    "$root/ReYogaSMCApp/Preferences/Services/EFIInstallation.swift" \
    "$root/ReYogaSMCApp/Preferences/Services/UpdateManifest.swift" \
    "$root/ReYogaSMCApp/Preferences/Services/UpdateArchive.swift" \
    "$root/ReYogaSMCApp/Preferences/Services/UpdateTransaction.swift" \
    "$root/ReYogaSMCUpdateInstaller/main.swift" -o "$output"
