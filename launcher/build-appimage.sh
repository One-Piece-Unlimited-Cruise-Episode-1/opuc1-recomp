#!/usr/bin/env bash
# Packages launcher/Opuc1Recomp.Setup.Linux as a self-contained AppImage: a single file anyone can
# fetch and execute with no git clone, no `dotnet` install, and no system disc tool. The setup and
# the translator are published as Native AOT binaries, and `nodtool` (a prebuilt MIT/Apache-2.0
# CLI from encounter/nod, see NodToolProvider.cs) is bundled too - AppRun passes --translator-bin and
# --disc-tool-bin so local-build.sh/DiscTool.cs skip their from-source/download fallbacks entirely.
# A pruned native clang/lld/cmake/ninja toolchain (see prepare-portable-tools.sh) is bundled the
# same way - AppRun passes --cc/--cxx/--fuse-ld/--cmake/--ninja so local-build.sh never has to find
# a system compiler, CMake, or Ninja. It still relies on the host's C/C++ development files
# (glibc startup objects, libstdc++) and system pkg-config/Vulkan headers. A precompiled aurora +
# third-party package (see Prepare-NativePrebuilt.sh) is bundled the same way too - AppRun passes
# --native-prebuilt-dir so local-build.sh never compiles third_party/aurora from source.
#
# An AppImage mounts read-only, but local-build.sh writes generated/, native-build/, Assets/, etc.
# into the workspace it's given, and squashfs' 128 KiB zstd blocks compress a toolchain poorly. So
# everything except the setup binary is packed into one xz stream, payload.tar.xz, and AppRun
# (written below) unpacks it with the setup's own decoder (unpack-payload, PayloadBundle.cs) into a
# writable cache directory on the first run of each AppImage version. The read-only trees
# (toolchain/, native-prebuilt/, tools/ with translator-cli and nodtool) are replaced whole; the
# workspace sources (runtime/, third_party/, projects/, launcher/) are synced so unchanged files keep
# their timestamps - generated/, native-build/ and Assets/ live only in that cache and are never
# touched, so local-build.sh's own incremental caching survives across runs and across AppImage
# updates. translator/ isn't part of the snapshot at all: it's published as its own Native AOT
# binary (tools/translator-cli) below. Every tool path CMake and Ninja record points into the cache
# ($CACHE/toolchain/bin/clang, ...), which stays the same string across runs, so a new FUSE mount
# point never forces a rebuild.
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
workspace=$(cd "$script_dir/.." && pwd)

# `uname -m` reports the *kernel's* architecture, which can differ from userspace (an aarch64
# kernel can run a 32-bit armhf userland). What matters here is which userspace binaries (dotnet,
# appimagetool) will actually run, so this reads the ELF header of this script's own running bash
# interpreter. /proc/$$/exe (not /proc/self/exe, which would resolve to readlink itself) is this
# shell's own PID. EI_CLASS (byte 4: 1=32-bit, 2=64-bit) and e_machine (bytes 18-19: 3=EM_386,
# 40=EM_ARM, 62=EM_X86_64, 183=EM_AARCH64) are read as little-endian bytes, which every real-world
# x86/ARM Linux userland uses.
elf_exe=$(readlink -f "/proc/$$/exe")
elf_class=$(od -An -t u1 -j 4 -N 1 "$elf_exe" | tr -d ' ')
elf_machine_lo=$(od -An -t u1 -j 18 -N 1 "$elf_exe" | tr -d ' ')
elf_machine_hi=$(od -An -t u1 -j 19 -N 1 "$elf_exe" | tr -d ' ')
elf_machine=$(( elf_machine_hi * 256 + elf_machine_lo ))

# Mirrors the host-architecture detection NodToolProvider.cs does (RuntimeInformation.
# OSArchitecture) so this script's dotnet RID and appimagetool selection agree with the nodtool
# binary that code path resolves below.
case "$elf_class:$elf_machine" in
    2:62)
        dotnet_rid=linux-x64
        appimagetool_arch=x86_64
        ;;
    2:183)
        dotnet_rid=linux-arm64
        appimagetool_arch=aarch64
        ;;
    *)
        echo "build-appimage.sh: unsupported userspace architecture (ELF class $elf_class, machine $elf_machine) - a 64-bit x86_64 or aarch64 userland is required" >&2
        exit 1
        ;;
esac

output_dir="$workspace/launcher/dist"
appimagetool_override=""

# Same guard as Prepare-NativePrebuilt.sh: a value-taking option must not swallow a missing,
# empty, or option-like value.
require_value() {
    if [[ $# -lt 2 || -z "$2" ]]; then
        echo "build-appimage.sh: $1 requires a value" >&2
        exit 1
    fi
    if [[ "$2" == --* || "$2" == -h ]]; then
        echo "build-appimage.sh: $1 requires a value; \"$2\" looks like another option" >&2
        exit 1
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --output-dir) require_value "$@"; output_dir=$2; shift 2 ;;
        --appimagetool) require_value "$@"; appimagetool_override=$2; shift 2 ;;
        -h|--help)
            echo "Usage: build-appimage.sh [--output-dir DIR] [--appimagetool PATH]"
            exit 0
            ;;
        *) echo "build-appimage.sh: unknown argument: $1" >&2; exit 1 ;;
    esac
done

[[ -f "$workspace/third_party/aurora/CMakeLists.txt" ]] ||
    { echo "build-appimage.sh: third_party/aurora is missing or empty" >&2; exit 1; }
[[ -f "$workspace/projects/opuc1/recomp.yml" ]] ||
    { echo "build-appimage.sh: projects/opuc1/recomp.yml is missing" >&2; exit 1; }

appdir="$workspace/launcher/artifacts/appimage-build/AppDir"
# Everything but the setup binary goes into one xz payload (payload.tar.xz) that AppRun unpacks once
# per version: xz over the whole tree compresses far better than squashfs' 128 KiB zstd blocks.
payload_root="$workspace/launcher/artifacts/appimage-build/payload"
rm -rf "$appdir" "$payload_root"
mkdir -p "$appdir/usr/bin" "$payload_root/tools" "$payload_root/workspace/launcher" "$payload_root/workspace/projects"

# Native AOT (the csproj sets PublishAot and the size options): one native file, no runtime to
# bundle. It needs clang and zlib development files here, and runs on this build host's glibc or newer.
echo "Publishing the setup (Native AOT $dotnet_rid)..."
publish_tmp="$workspace/launcher/artifacts/appimage-build/publish"
rm -rf "$publish_tmp"
dotnet publish "$workspace/launcher/Opuc1Recomp.Setup.Linux" -c Release -r "$dotnet_rid" \
    -o "$publish_tmp"
cp "$publish_tmp/opuc1-recomp-setup" "$appdir/usr/bin/opuc1-recomp-setup"
chmod +x "$appdir/usr/bin/opuc1-recomp-setup"

# Published as a Native AOT binary too, so an AppImage user never needs a `dotnet` SDK on
# PATH at all - local-build.sh is told about it via --translator-bin and skips its own
# dotnet-build-from-source step entirely.
echo "Publishing the translator (Native AOT $dotnet_rid)..."
translator_publish_tmp="$workspace/launcher/artifacts/appimage-build/publish-translator"
rm -rf "$translator_publish_tmp"
dotnet publish "$workspace/translator/src/Translator.Cli" -c Release -r "$dotnet_rid" \
    -o "$translator_publish_tmp"
cp "$translator_publish_tmp/Translator.Cli" "$payload_root/tools/translator-cli"
chmod +x "$payload_root/tools/translator-cli"

# Resolved via the shared Opuc1Recomp.Setup.Common.Cli helper (also used by Build-Installer.ps1 on
# Windows) rather than a second curl/version-pin copy here, so there is exactly one place that
# knows the nodtool version/URL/platform-asset mapping (launcher/artifacts/nodtool).
echo "Resolving nodtool..."
nodtool_path=$(dotnet run --project "$workspace/launcher/Opuc1Recomp.Setup.Common.Cli" -c Release -- \
    --workspace "$workspace" | tail -n1)
cp "$nodtool_path" "$payload_root/tools/nodtool"
chmod +x "$payload_root/tools/nodtool"

echo "Preparing the portable clang/lld/cmake/ninja toolchain ($appimagetool_arch)..."
bash "$script_dir/prepare-portable-tools.sh" --arch "$appimagetool_arch"
mkdir -p "$payload_root/toolchain"
cp -a "$workspace/launcher/artifacts/portable-tools/toolchain-$appimagetool_arch"/. "$payload_root/toolchain/"

# Precompiled aurora + third-party package (see Prepare-NativePrebuilt.sh) so a user's own
# local-build.sh never has to compile aurora itself, nor on x86_64 the game-independent runtime.
# Re-harvesting recompiles that closure with the toolchain above, so this is skipped unless
# --print-fingerprint-only (a fast, build-free check) says the existing package no longer matches
# the current compiler, flags, aurora sources or runtime sources.
native_prebuilt_dir="$workspace/launcher/artifacts/native-prebuilt-$appimagetool_arch"
echo "Checking whether the precompiled aurora + third-party package ($appimagetool_arch) is current..."
current_fingerprint=$(bash "$script_dir/Prepare-NativePrebuilt.sh" --arch "$appimagetool_arch" --print-fingerprint-only)
package_current=0
if [[ -f "$native_prebuilt_dir/provenance.json" ]]; then
    package_current=$(CURRENT_FINGERPRINT="$current_fingerprint" python3 - "$native_prebuilt_dir/provenance.json" <<'PY'
import json
import os
import sys

provenance = json.load(open(sys.argv[1], encoding="utf-8"))
current = dict(line.split("=", 1) for line in os.environ["CURRENT_FINGERPRINT"].splitlines() if line)
fields = {
    "compiler_sha256": "CompilerSha256",
    "flag_fingerprint": "FlagFingerprint",
    "aurora_fingerprint": "AuroraSourceFingerprint",
    # Only printed on x86_64, so a package without the runtime archive is stale there.
    "runtime_fingerprint": "RuntimeSourceFingerprint",
}
print(1 if all(provenance.get(v) == current.get(k) for k, v in fields.items()) else 0)
PY
    )
fi
if [[ "$package_current" == "1" ]]; then
    echo "Native prebuilt package is current; reusing $native_prebuilt_dir"
else
    echo "Native prebuilt package is missing or stale; harvesting a fresh one (compiles aurora once, can take a while)..."
    bash "$script_dir/Prepare-NativePrebuilt.sh" --arch "$appimagetool_arch"
fi
mkdir -p "$payload_root/native-prebuilt"
cp -a "$native_prebuilt_dir/." "$payload_root/native-prebuilt/"

echo "Staging the bundled workspace snapshot..."
cp -r "$workspace/runtime" "$payload_root/workspace/runtime"
cp -r "$workspace/third_party" "$payload_root/workspace/third_party"
# Only the supported release's project (projects/opuc1); the reference symbol maps are developer-only.
cp -r "$workspace/projects/opuc1" "$payload_root/workspace/projects/opuc1"
# Ship source bytes, never submodule checkout pointers or embedded Git databases.
find "$payload_root/workspace" -name .git -prune -exec rm -rf {} +
# Dependency checkouts a developer's aurora tree may have accumulated, and runtime/build, are
# build output, not release inputs. The vendored extern/ sources aurora ships stay.
rm -rf "$payload_root/workspace/runtime/build" "$payload_root/workspace/third_party/aurora/build"
cp "$workspace/launcher/local-build.sh" "$workspace/launcher/build-cache.sh" \
    "$workspace/launcher/Directory.Build.props" "$payload_root/workspace/launcher/"

# The translation identity (build-cache.sh) covers the runtime's native registrations through this
# index, so it is extracted from exactly the bundled runtime sources.
echo "Extracting the runtime native index..."
"$payload_root/tools/translator-cli" emit-native-index \
    --native-source-dir "$payload_root/workspace/runtime/src" \
    --out "$payload_root/workspace/runtime/native-index.json"
[[ -f "$payload_root/workspace/runtime/native-index.json" ]] || { echo "build-appimage.sh: the native index was not written" >&2; exit 1; }

# A bundled runtime that fingerprints differently from the shipped archive would make every
# installation silently compile the runtime from source.
if [[ "$appimagetool_arch" == x86_64 ]]; then
    staged_runtime_fingerprint=$("$workspace/launcher/artifacts/portable-tools/toolchain-$appimagetool_arch/bin/cmake" \
        -DMKW_RUNTIME_DIR="$payload_root/workspace/runtime" -P "$payload_root/workspace/runtime/cmake/RuntimeFingerprint.cmake" |
        sed -n 's/^runtime_fingerprint=//p')
    packaged_runtime_fingerprint=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("RuntimeSourceFingerprint", ""))' \
        "$payload_root/native-prebuilt/provenance.json")
    if [[ -z "$staged_runtime_fingerprint" || "$staged_runtime_fingerprint" != "$packaged_runtime_fingerprint" ]]; then
        echo "build-appimage.sh: the bundled runtime ($staged_runtime_fingerprint) does not match the precompiled runtime archive ($packaged_runtime_fingerprint)" >&2
        exit 1
    fi
fi

# AppRun re-syncs the bundled directories into the writable cache only when this changes, so it
# must change whenever any of them did - a bare commit hash gets this wrong for an uncommitted
# change. A dirty tree appends a fresh timestamp so it never matches a previous build's stamp; a
# clean tree (a real tagged release) keeps the stable commit-hash behavior.
if git -C "$workspace" rev-parse HEAD >/dev/null 2>&1; then
    version=$(git -C "$workspace" rev-parse HEAD)
    if [[ -n "$(git -C "$workspace" status --porcelain 2>/dev/null)" ]]; then
        version="$version-dirty-$(date -u +%s)"
    fi
    echo "$version" > "$payload_root/workspace/.bundle-version"
else
    date -u +%s > "$payload_root/workspace/.bundle-version"
fi

# The payload: one pax tar (sorted, numeric owner 0, recorded modification times) as one xz stream.
# A single block (-T1) lets LZMA2 match across the whole tree, which is why it beats squashfs; the x86
# BCJ filter is added on x86_64 only (XzDecoderStream decodes x86 BCJ, and this runner's xz has no
# arm64 filter). The setup binary is the one thing left outside it, since it does the unpacking.
echo "Packing the payload (xz, can take several minutes)..."
xz_filters=(--lzma2=preset=9e,dict=256MiB)
[[ "$appimagetool_arch" == x86_64 ]] && xz_filters=(--x86 "${xz_filters[@]}")
tar --sort=name --format=pax --owner=0 --group=0 --numeric-owner \
    --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
    -C "$payload_root" -cf - . |
    xz "${xz_filters[@]}" --check=crc64 -T1 -c > "$appdir/payload.tar.xz"
cp "$payload_root/workspace/.bundle-version" "$appdir/bundle-version"
# The AppImage's own setup must read back exactly what was packed before it is released.
verify_dir=$(mktemp -d "$workspace/launcher/artifacts/appimage-build/verify.XXXXXX")
"$appdir/usr/bin/opuc1-recomp-setup" unpack-payload --payload "$appdir/payload.tar.xz" --into "$verify_dir/tree"
diff -r --no-dereference "$payload_root" "$verify_dir/tree" ||
    { echo "build-appimage.sh: the unpacked payload differs from the staged tree" >&2; exit 1; }
rm -rf "$verify_dir"
echo "Payload: $(du -b "$appdir/payload.tar.xz" | cut -f1) bytes from $(du -sb "$payload_root" | cut -f1) bytes"

echo "Writing AppRun..."
cat > "$appdir/AppRun" <<'APPRUN'
#!/bin/bash
set -euo pipefail
HERE="$(dirname "$(readlink -f "$0")")"
SETUP="$HERE/usr/bin/opuc1-recomp-setup"
# --version and --help answer from the setup binary alone, without unpacking anything.
for argument in "$@"; do
    case "$argument" in --version|--help|-h) exec "$SETUP" "$@" ;; esac
done
# The runtime's own per-user directory (kApplicationDirectoryName); the setup keeps its state there.
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/One Piece Unlimited Recompilation Episode 1"
CACHE="$DATA/workspace"
mkdir -p "$CACHE"
# The payload (toolchain, precompiled package, translator, nodtool, workspace sources) is unpacked once
# per AppImage version. Not safe against two first runs racing; run one setup operation at a time.
if [ ! -f "$CACHE/.bundle-version" ] || [ "$(cat "$HERE/bundle-version")" != "$(cat "$CACHE/.bundle-version")" ] ||
   [ ! -x "$CACHE/toolchain/bin/clang" ] || [ ! -x "$CACHE/tools/translator-cli" ] || [ ! -d "$CACHE/native-prebuilt" ]; then
    staging=$(mktemp -d "$DATA/.unpack.XXXXXX")
    trap 'rm -rf "$staging"' EXIT
    echo "Unpacking the setup files (once per version)..." >&2
    "$SETUP" unpack-payload --payload "$HERE/payload.tar.xz" --into "$staging" >&2
    # Read-only trees are replaced whole; an older AppImage left symlinks to its mount here. CMake and
    # Ninja keep seeing the same $CACHE/toolchain path strings, so the incremental build survives.
    for dir in toolchain native-prebuilt tools; do
        rm -rf "${CACHE:?}/$dir"
        mv "$staging/$dir" "$CACHE/$dir"
    done
    # Source inputs are synced: unchanged files keep their timestamps.
    source "$staging/workspace/launcher/build-cache.sh"
    opuc_sync_tree "$staging/workspace" "$CACHE" runtime third_party projects launcher >&2
    cp "$staging/workspace/.bundle-version" "$CACHE/.bundle-version"
    rm -rf "$staging"
    trap - EXIT
fi
exec "$SETUP" --workspace "$CACHE" \
    --translator-bin "$CACHE/tools/translator-cli" \
    --disc-tool-bin "$CACHE/tools/nodtool" \
    --cc "$CACHE/toolchain/bin/clang" \
    --cxx "$CACHE/toolchain/bin/clang++" \
    --fuse-ld lld \
    --cmake "$CACHE/toolchain/bin/cmake" \
    --ninja "$CACHE/toolchain/bin/ninja" \
    --native-prebuilt-dir "$CACHE/native-prebuilt" "$@"
APPRUN
chmod +x "$appdir/AppRun"

echo "Writing desktop entry and icon..."
# Terminal=true: started from a file manager, the setup runs its guided console flow (disc image
# prompt, install, launch) in a terminal window.
cat > "$appdir/opuc1-recomp-setup.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=One Piece: Unlimited Recompilation Episode 1 Setup
Comment=Build and launch One Piece Unlimited Cruise Episode 1 natively from your own disc
Exec=AppRun
Icon=opuc1-recomp-setup
Categories=Game;
Terminal=true
DESKTOP

# The game's own icon is game art and is generated on the user's machine from their disc, so the
# setup itself ships with a plain placeholder icon (appimagetool refuses to package without one).
python3 - "$appdir/opuc1-recomp-setup.png" <<'PY'
import struct
import sys
import zlib

path = sys.argv[1]


def chunk(tag: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))


width = height = 256
row = b"\x00" + bytes([0x3A, 0x5F, 0x8F, 0xFF]) * width  # filter byte + opaque blue-grey pixels
raw = row * height
ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
idat = zlib.compress(raw, 9)

with open(path, "wb") as handle:
    handle.write(b"\x89PNG\r\n\x1a\n")
    handle.write(chunk(b"IHDR", ihdr))
    handle.write(chunk(b"IDAT", idat))
    handle.write(chunk(b"IEND", b""))
PY

echo "Resolving appimagetool..."
appimagetool="$appimagetool_override"
if [[ -z "$appimagetool" ]]; then
    # Cache path is arch-tagged so a workspace shared across an x86_64 and an aarch64 machine never
    # picks up the wrong architecture's cached binary.
    appimagetool="$workspace/launcher/artifacts/appimagetool-$appimagetool_arch"
    if [[ ! -x "$appimagetool" ]]; then
        echo "Downloading appimagetool ($appimagetool_arch)..."
        mkdir -p "$(dirname "$appimagetool")"
        curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 \
            "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-$appimagetool_arch.AppImage" \
            -o "$appimagetool.part"
        mv "$appimagetool.part" "$appimagetool"
        chmod +x "$appimagetool"
    fi
fi

# appimagetool would download the type2 runtime itself, once and without retrying; a single failed
# GitHub download (seen as "server returned status code 618" on the 0.9.10 aarch64 release job)
# then fails the release. Fetch it here with retries and hand it over with --runtime-file.
echo "Resolving the AppImage runtime..."
runtime_file="$workspace/launcher/artifacts/appimage-runtime-$appimagetool_arch"
if [[ ! -s "$runtime_file" ]]; then
    echo "Downloading the AppImage runtime ($appimagetool_arch)..."
    mkdir -p "$(dirname "$runtime_file")"
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 \
        "https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-$appimagetool_arch" \
        -o "$runtime_file.part"
    if [[ "$(head -c 4 "$runtime_file.part" | od -An -tx1 | tr -d ' \n')" != 7f454c46 ]]; then
        rm -f "$runtime_file.part"
        echo "The downloaded AppImage runtime ($appimagetool_arch) is not an ELF file." >&2
        exit 1
    fi
    mv "$runtime_file.part" "$runtime_file"
fi

mkdir -p "$output_dir"
echo "Packaging..."
# appimagetool detects the target architecture from the first ELF executable it finds in the
# AppDir; AppRun here is a shell script, not ELF, so ARCH must be set explicitly.
output_name="opuc1-recomp-setup-$appimagetool_arch.AppImage"
# The squashfs now holds the setup binary, AppRun and the already-compressed payload. zstd stays the
# codec (the embedded type2 runtime is built for it); level 22 only makes packing slower.
ARCH="$appimagetool_arch" "$appimagetool" --comp zstd --runtime-file "$runtime_file" \
    --mksquashfs-opt -Xcompression-level --mksquashfs-opt 22 \
    "$appdir" "$output_dir/$output_name"
echo "Built: $output_dir/$output_name"
