#!/usr/bin/env bash
# Prepares a self-contained native-Linux build toolchain bundled into the AppImage by
# build-appimage.sh, so a user needs no `clang`/`cmake`/`ninja` of their own to build the
# translated game (mirrors why Windows bundles llvm-mingw + CMake + Ninja via
# Prepare-PortableTools.ps1 - this is that script's Linux counterpart, for the same reason).
#
# clang/lld/llvm-ar: this project's own slim LLVM build (build-slim-llvm.sh, published by
# .github/workflows/toolchain.yml as a release asset of this repository and pinned below by
# SHA-256): llvmorg-22.1.8 with only the host architecture's back end, clang, lld and llvm-ar as one
# multicall binary (bin/llvm, the tool names are symlinks to it), plus clang's builtin headers. It
# replaced the official LLVM release, which carries every back end and links clang, lld and llvm-ar
# statically each on its own (~100 MiB compressed per arch after pruning). The host's libstdc++ is
# used, as before; libc++ and the sanitizer runtimes are not bundled.
# OPUC_SLIM_LLVM_ARCHIVE=<file> uses a locally built archive instead of the pinned download (for
# trying a new build before it is published; the pinned hash is not checked then).
#
# cmake: pruned from the official Kitware GitHub release tarball down to bin/cmake (not
# ccmake/cmake-gui/cpack/ctest, which local-build.sh never invokes) plus the Modules/Templates
# CMake needs at runtime (found relative to bin/cmake via CMAKE_ROOT auto-detection - Help/doc/man/
# the desktop-integration files under share/ are documentation/GUI-only and dropped). Verified with
# a real configure+build using the pruned cmake+ninja+clang together.
#
# ninja: the official ninja-build GitHub release zip, used as-is - it is already a single small
# (~130 KiB compressed) static-ish binary with nothing to prune.
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
workspace=$(cd "$script_dir/.." && pwd)

llvm_version=22.1.8
# The release of this repository that carries the slim LLVM archives (toolchain.yml).
slim_llvm_release=toolchain-llvm-22.1.8-r4
cmake_version=4.3.3
ninja_version=1.13.2
destination="$script_dir/artifacts/portable-tools"
arch=""

usage() {
    cat <<'EOF'
Usage: prepare-portable-tools.sh --arch {x86_64|aarch64} [--destination DIR]

  --arch ARCH          Target architecture (required)
  --destination DIR     Where the toolchain is written, as DIR/toolchain-ARCH
                        (default: launcher/artifacts/portable-tools)
EOF
}

# Same guard as Prepare-NativePrebuilt.sh: a value-taking option must not swallow a missing,
# empty, or option-like value.
require_value() {
    if [[ $# -lt 2 || -z "$2" ]]; then
        echo "prepare-portable-tools.sh: $1 requires a value" >&2
        exit 1
    fi
    if [[ "$2" == --* || "$2" == -h ]]; then
        echo "prepare-portable-tools.sh: $1 requires a value; \"$2\" looks like another option" >&2
        exit 1
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch) require_value "$@"; arch=$2; shift 2 ;;
        --destination) require_value "$@"; destination=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "prepare-portable-tools.sh: unknown argument: $1" >&2; exit 1 ;;
    esac
done

case "$arch" in
    x86_64) slim_llvm_asset=slim-llvm-$llvm_version-linux-x86_64.tar.xz
            slim_llvm_sha256=5e8f4f8c8e44b6f95d7db6943557a181b11575af8c3edccaa474e6e5b1c93611
            cmake_release_arch=x86_64
            cmake_sha256=927b2368a946c37269c3a66225ab00544e756459cdd0b5d0da438694fb9ff802
            ninja_asset=ninja-linux.zip
            ninja_sha256=5749cbc4e668273514150a80e387a957f933c6ed3f5f11e03fb30955e2bbead6 ;;
    aarch64) slim_llvm_asset=slim-llvm-$llvm_version-linux-aarch64.tar.xz
            slim_llvm_sha256=81fdaab543fc4989d68636039b6ca14dcc85326d6cbdafff6640090009b52100
            cmake_release_arch=aarch64
            cmake_sha256=9ea38356dbd3e32e51029a3e09a0f2f8e117ef4fbcaad7a21ffb36409bbd5cb4
            ninja_asset=ninja-linux-aarch64.zip
            ninja_sha256=fd2cacc8050a7f12a16a2e48f9e06fca5c14fc4c2bee2babb67b58be17a607fc ;;
    *) echo "prepare-portable-tools.sh: --arch must be x86_64 or aarch64" >&2; usage; exit 1 ;;
esac

destination=$(mkdir -p "$destination" && cd "$destination" && pwd)
toolchain_dir="$destination/toolchain-$arch"
downloads="$script_dir/artifacts/downloads"
mkdir -p "$downloads"

sha256_of() { sha256sum "$1" | awk '{print $1}'; }

download_verified() {
    # $1 = destination path, $2 = URL, $3 = expected sha256
    local dest=$1 url=$2 expected=$3
    if [[ -f "$dest" ]] && [[ "$(sha256_of "$dest")" == "$expected" ]]; then return; fi
    echo "prepare-portable-tools.sh: downloading $(basename "$dest")..."
    local tmp="$dest.partial"
    rm -f "$tmp"
    curl -fL --progress-bar -o "$tmp" "$url"
    local actual
    actual=$(sha256_of "$tmp")
    if [[ "$actual" != "$expected" ]]; then
        echo "prepare-portable-tools.sh: $(basename "$dest") hash mismatch: expected $expected, got $actual" >&2
        rm -f "$tmp"
        exit 1
    fi
    mv "$tmp" "$dest"
}

if [[ -x "$toolchain_dir/bin/clang" && -x "$toolchain_dir/bin/ninja" && -x "$toolchain_dir/bin/cmake" &&
      "$(cat "$toolchain_dir/.prune-version" 2>/dev/null)" == 4 ]]; then
    echo "prepare-portable-tools.sh: reusing existing toolchain at $toolchain_dir"
    exit 0
fi

work="$destination/.building-toolchain-$arch"
rm -rf "$work"
mkdir -p "$work/bin"

# --- clang/lld/llvm-ar: the slim LLVM (build-slim-llvm.sh) ---
if [[ -n "${OPUC_SLIM_LLVM_ARCHIVE:-}" ]]; then
    llvm_archive=$OPUC_SLIM_LLVM_ARCHIVE
    [[ -f "$llvm_archive" ]] || { echo "prepare-portable-tools.sh: OPUC_SLIM_LLVM_ARCHIVE=$llvm_archive does not exist" >&2; exit 1; }
    echo "prepare-portable-tools.sh: using the local slim LLVM $llvm_archive (not the pinned download)"
else
    [[ -n "$slim_llvm_sha256" ]] || {
        echo "prepare-portable-tools.sh: no slim LLVM is pinned for $arch yet; run .github/workflows/toolchain.yml and pin its SHA-256, or set OPUC_SLIM_LLVM_ARCHIVE" >&2
        exit 1
    }
    llvm_archive="$downloads/$slim_llvm_asset"
    download_verified "$llvm_archive" \
        "https://github.com/One-Piece-Unlimited-Cruise-Episode-1/opuc1-recomp/releases/download/$slim_llvm_release/$slim_llvm_asset" \
        "$slim_llvm_sha256"
fi
echo "prepare-portable-tools.sh: unpacking $(basename "$llvm_archive")..."
tar -xJf "$llvm_archive" -C "$work"
for tool in llvm clang-22 clang clang++ ld.lld lld llvm-ar llvm-ranlib; do
    [[ -x "$work/bin/$tool" ]] || { echo "prepare-portable-tools.sh: the slim LLVM has no bin/$tool" >&2; exit 1; }
done
# Builtin headers for targets and languages local-build.sh never compiles for: other CPU families'
# intrinsics, GPU/offload, CUDA/HIP, OpenCL, and the sanitizer/XRay/profile interfaces whose runtimes
# are not bundled. The host architecture's own headers stay (arm_* on aarch64, the x86 ones on x86_64).
resource_dirs=("$work"/lib/clang/*/)
[[ ${#resource_dirs[@]} -eq 1 && -d "${resource_dirs[0]}include" ]] ||
    { echo "prepare-portable-tools.sh: expected one clang resource directory in the slim LLVM" >&2; exit 1; }
builtin_headers="${resource_dirs[0]}include"
rm -rf "$builtin_headers"/{sanitizer,xray,fuzzer,profile,orc,ppc_wrappers,cuda_wrappers,openmp_wrappers,llvm_libc_wrappers,llvm_offload_wrappers,zos_wrappers}
rm -f "$builtin_headers"/{riscv,hexagon,hvx_hexagon,sifive,andes,velintrin,lasx,lsx,larch,wasm,nvptx,amdgpu,s390,htm,opencl-c}*.h \
    "$builtin_headers"/__clang_cuda_*.h "$builtin_headers"/__clang_hip_*.h \
    "$builtin_headers"/{altivec,vecintrin,msa}.h
if [[ $arch == x86_64 ]]; then
    rm -f "$builtin_headers"/arm*.h
fi

# Marks a toolchain directory staged from the slim LLVM, so an older one (pruned official release,
# prune version 3) is rebuilt.
echo 4 > "$work/.prune-version"

# --- cmake, pruned from the official Kitware release ---

cmake_share_version=${cmake_version%.*}
cmake_archive_name="cmake-$cmake_version-linux-$cmake_release_arch.tar.gz"
cmake_archive="$downloads/$cmake_archive_name"
download_verified "$cmake_archive" \
    "https://github.com/Kitware/CMake/releases/download/v$cmake_version/$cmake_archive_name" \
    "$cmake_sha256"

cmake_extract_root="$script_dir/artifacts/.extract-cmake-$arch"
rm -rf "$cmake_extract_root"
mkdir -p "$cmake_extract_root"
echo "prepare-portable-tools.sh: extracting $cmake_archive_name..."
tar -xzf "$cmake_archive" -C "$cmake_extract_root"

cmake_src="$cmake_extract_root/${cmake_archive_name%.tar.gz}"
[[ -d "$cmake_src" ]] || { echo "prepare-portable-tools.sh: unexpected archive layout, expected $cmake_src" >&2; exit 1; }

mkdir -p "$work/share/cmake-$cmake_share_version"
cp -a "$cmake_src/bin/cmake" "$work/bin/"
cp -a "$cmake_src/share/cmake-$cmake_share_version/Modules" "$cmake_src/share/cmake-$cmake_share_version/Templates" \
    "$work/share/cmake-$cmake_share_version/"
rm -rf "$cmake_extract_root"

# --- ninja, used as-is ---

ninja_archive="$downloads/ninja-$ninja_version-$arch.zip"
download_verified "$ninja_archive" \
    "https://github.com/ninja-build/ninja/releases/download/v$ninja_version/$ninja_asset" \
    "$ninja_sha256"
echo "prepare-portable-tools.sh: staging ninja $ninja_version..."
unzip -oq "$ninja_archive" -d "$work/bin"
chmod +x "$work/bin/ninja"

cat > "$work/LICENSE.txt" <<EOF
Portable build tools bundled by the One Piece: Unlimited Recompilation Episode 1 setup

clang/lld/llvm-ar $llvm_version (slim build of llvmorg-$llvm_version for Linux/$arch, see SLIM-LLVM.txt)
  https://github.com/llvm/llvm-project/releases/tag/llvmorg-$llvm_version
  Apache License v2.0 with LLVM Exceptions:
  https://github.com/llvm/llvm-project/blob/llvmorg-$llvm_version/LICENSE.TXT

CMake $cmake_version
  https://github.com/Kitware/CMake
  BSD 3-Clause License

Ninja $ninja_version
  https://github.com/ninja-build/ninja
  Apache License 2.0
EOF

echo "prepare-portable-tools.sh: testing the toolchain..."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
cat > "$test_dir/t.cpp" <<'EOF'
#include <vector>
#include <cstdio>
int main() {
    std::vector<int> v{1, 2, 3};
    int sum = 0;
    for (int x : v) sum += x;
    return sum == 6 ? 0 : 1;
}
EOF
"$work/bin/clang++" -std=c++20 -fuse-ld=lld "$test_dir/t.cpp" -o "$test_dir/t"
"$test_dir/t"

# Also exercised together through CMake+Ninja, exactly how local-build.sh drives them - a plain
# clang++ invocation above would not catch a broken CMAKE_ROOT (Modules/Templates) or a Ninja that
# can't find the compiler.
cat > "$test_dir/CMakeLists.txt" <<'EOF'
cmake_minimum_required(VERSION 3.25)
project(test CXX)
add_executable(test t.cpp)
EOF
"$work/bin/cmake" -S "$test_dir" -B "$test_dir/build" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$work/bin/ninja" -DCMAKE_CXX_COMPILER="$work/bin/clang++" >/dev/null
"$work/bin/cmake" --build "$test_dir/build" >/dev/null
"$test_dir/build/test"

rm -rf "$test_dir"
trap - EXIT

rm -rf "$toolchain_dir"
mv "$work" "$toolchain_dir"
echo "prepare-portable-tools.sh: toolchain ready at $toolchain_dir ($(du -sh "$toolchain_dir" | cut -f1))"
