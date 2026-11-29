#!/bin/bash
# Entry point of "One Piece Unlimited Recompilation Episode 1 Setup.app" (Contents/MacOS/Opuc1RecompSetup
# opens it in Terminal). The app carries the setup as Resources/bundle.tar.xz, the same xz bundle that
# follows setup-run-header.sh in opuc1-recomp-setup-macos.run: pkgbuild's own payload compression is
# much weaker. It is unpacked once per version into the same Application Support folder the .run uses,
# so the two share one copy, then setup.command runs from there.
set -euo pipefail
resources=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
version=$(<"$resources/bundle-version")
[[ -n "$version" && "$version" != */* ]] || { printf 'opuc1-recomp-setup: the app bundle has no valid version\n' >&2; exit 1; }

setup_root="$HOME/Library/Application Support/One Piece Unlimited Recompilation Episode 1/Setup"
bundle="$setup_root/$version"
if [[ ! -x "$bundle/opuc1-recomp-setup" || ! -x "$bundle/setup.command" ]]; then
    mkdir -p "$setup_root"
    staging=$(mktemp -d "$setup_root/.unpack.XXXXXX")
    trap 'rm -rf "$staging"' EXIT
    printf 'Unpacking the setup (once per version)...\n'
    /usr/bin/tar -xJf "$resources/bundle.tar.xz" -C "$staging" \
        || { printf 'opuc1-recomp-setup: could not unpack %s; reinstall the setup package\n' "$resources/bundle.tar.xz" >&2; exit 1; }
    # Not safe against two first runs racing; run one setup operation at a time.
    rm -rf "$bundle"
    mv "$staging" "$bundle"
    trap - EXIT
    # Older versions are never run again once this one is unpacked.
    find "$setup_root" -mindepth 1 -maxdepth 1 ! -name "$version" ! -name '.unpack.*' -exec rm -rf {} +
fi
exec "$bundle/setup.command" "$@"
