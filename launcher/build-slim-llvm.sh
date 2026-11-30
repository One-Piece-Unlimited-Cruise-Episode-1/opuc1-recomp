#!/usr/bin/env bash
# Builds the Linux compiler the AppImage bundles (prepare-portable-tools.sh): clang, lld and llvm-ar/ranlib
# for the host architecture only, as ONE multicall binary (LLVM_TOOL_LLVM_DRIVER_BUILD) that the tool
# names are symlinks to. The official LLVM release it replaces carries every LLVM back end and links
# clang, lld and llvm-ar statically each on its own, so the same LLVM code was in the AppImage three
# times over (~100 MiB compressed per architecture).
#
# Source: llvmorg-22.1.8 (ca7933e47d3a), the same commit as the Windows toolchain (llvm-mingw 20260616).
# The previous Linux toolchain came from LLVM pull request 222821 on top of that tag, which only changes
# the release build to link libxml2 statically (clang/cmake/caches/Release.cmake and five llvm/cmake
# files, no compiler source); this build does not use libxml2 at all, so the plain tag is enough.
#
# Optimization: ThinLTO with the host clang and lld, plus PGO from an --instrumented training build.
#
#   bash launcher/build-slim-llvm.sh --source DIR --arch x86_64|aarch64 --output FILE.tar.xz [--build-dir DIR]
#       [--jobs N] [--instrumented --profile-dir DIR | --profile FILE.profdata] [--cc clang] [--cxx clang++]
set -euo pipefail

expected_commit=ca7933e47d3a3451d81e72ac174dcb5aa28b59d1
source_dir=""; arch=""; output=""; build_dir=""; jobs=$(nproc); profile=""; cc=clang; cxx=clang++
instrumented=0; profile_dir=""
require_value() {
    if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then echo "build-slim-llvm.sh: $1 requires a value" >&2; exit 1; fi
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --source) require_value "$@"; source_dir=$2; shift 2 ;;
        --arch) require_value "$@"; arch=$2; shift 2 ;;
        --output) require_value "$@"; output=$2; shift 2 ;;
        --build-dir) require_value "$@"; build_dir=$2; shift 2 ;;
        --jobs) require_value "$@"; jobs=$2; shift 2 ;;
        --profile) require_value "$@"; profile=$2; shift 2 ;;
        --instrumented) instrumented=1; shift ;;
        --profile-dir) require_value "$@"; profile_dir=$2; shift 2 ;;
        --cc) require_value "$@"; cc=$2; shift 2 ;;
        --cxx) require_value "$@"; cxx=$2; shift 2 ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        *) echo "build-slim-llvm.sh: unknown argument: $1" >&2; exit 1 ;;
    esac
done
[[ -n "$source_dir" && -n "$arch" && -n "$output" ]] || { echo "build-slim-llvm.sh: --source, --arch and --output are required" >&2; exit 1; }
case "$arch" in
    x86_64) llvm_target=X86; triple=x86_64-unknown-linux-gnu ;;
    aarch64) llvm_target=AArch64; triple=aarch64-unknown-linux-gnu ;;
    *) echo "build-slim-llvm.sh: --arch must be x86_64 or aarch64" >&2; exit 1 ;;
esac
[[ "$(uname -m)" == "$arch" ]] || { echo "build-slim-llvm.sh: build on an $arch host (this is $(uname -m))" >&2; exit 1; }
source_dir=$(cd "$source_dir" && pwd)
commit=$(git -C "$source_dir" rev-parse HEAD)
[[ "$commit" == "$expected_commit" ]] || { echo "build-slim-llvm.sh: source is at $commit, expected $expected_commit (llvmorg-22.1.8)" >&2; exit 1; }
: "${build_dir:=$source_dir/../build-$arch}"
mkdir -p "$build_dir"; build_dir=$(cd "$build_dir" && pwd)
mkdir -p "$(dirname "$output")"; output=$(cd "$(dirname "$output")" && pwd)/$(basename "$output")

# Driver tools nobody runs: everything that declares GENERATE_DRIVER except clang, lld and llvm-ar.
# Each one left on would be linked into the multicall binary.
unused_tools=(DSYMUTIL LLVM_CGDATA LLVM_CXXFILT LLVM_DEBUGINFOD LLVM_DEBUGINFOD_FIND LLVM_DWP LLVM_GSYMUTIL
    LLVM_IFS LLVM_LIBTOOL_DARWIN LLVM_LIPO LLVM_ML LLVM_MT LLVM_NM LLVM_OBJCOPY LLVM_OBJDUMP LLVM_RC
    LLVM_READOBJ LLVM_SIZE LLVM_SYMBOLIZER SANCOV)
tool_flags=()
for tool in "${unused_tools[@]}"; do tool_flags+=("-DLLVM_TOOL_${tool}_BUILD=OFF"); done
tool_flags+=(-DCLANG_TOOL_CLANG_INSTALLAPI_BUILD=OFF -DCLANG_TOOL_CLANG_SCAN_DEPS_BUILD=OFF)
# PGO, as the official release is built: an --instrumented build (no LTO) writes .profraw files into
# --profile-dir whenever it runs (train-slim-llvm-profile.sh), and the final build reads the merged
# --profile. Without a profile the result is about a fifth slower than a PGO-built clang.
profile_flags=(-DLLVM_ENABLE_LTO=Thin)
flavour=ThinLTO
if (( instrumented )); then
    [[ -z "$profile" && -n "$profile_dir" ]] || { echo "build-slim-llvm.sh: --instrumented needs --profile-dir and no --profile" >&2; exit 1; }
    mkdir -p "$profile_dir"; profile_dir=$(cd "$profile_dir" && pwd)
    profile_flags=(-DLLVM_ENABLE_LTO=OFF -DLLVM_BUILD_INSTRUMENTED=IR -DLLVM_PROFILE_DATA_DIR="$profile_dir")
    flavour="IR-instrumented (profile training only)"
elif [[ -n "$profile" ]]; then
    profile=$(cd "$(dirname "$profile")" && pwd)/$(basename "$profile")
    [[ -f "$profile" ]] || { echo "build-slim-llvm.sh: missing profile $profile" >&2; exit 1; }
    # toolchain.yml trains on x86_64 only, so on aarch64 the AArch64 back end (and anything else whose IR
    # differs between the two) finds no matching profile: expected, not worth a warning per function.
    profile_flags+=(-DLLVM_PROFDATA_FILE="$profile"
        "-DCMAKE_C_FLAGS=-Wno-profile-instr-out-of-date -Wno-profile-instr-unprofiled -Wno-backend-plugin"
        "-DCMAKE_CXX_FLAGS=-Wno-profile-instr-out-of-date -Wno-profile-instr-unprofiled -Wno-backend-plugin")
    flavour="ThinLTO + PGO (profile: $(basename "$profile"))"
fi

cmake -G Ninja -S "$source_dir/llvm" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER="$cc" -DCMAKE_CXX_COMPILER="$cxx" \
    -DLLVM_USE_LINKER=lld \
    -DLLVM_ENABLE_PROJECTS="clang;lld" \
    -DLLVM_TARGETS_TO_BUILD="$llvm_target" \
    -DLLVM_HOST_TRIPLE="$triple" -DLLVM_DEFAULT_TARGET_TRIPLE="$triple" \
    -DLLVM_TOOL_LLVM_DRIVER_BUILD=ON \
    -DLLVM_ENABLE_ASSERTIONS=OFF -DLLVM_ENABLE_BINDINGS=OFF -DLLVM_ENABLE_PIC=OFF \
    -DLLVM_STATIC_LINK_CXX_STDLIB=ON \
    -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF \
    -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF \
    -DCLANG_ENABLE_STATIC_ANALYZER=OFF -DCLANG_ENABLE_OBJC_REWRITER=OFF -DCLANG_PLUGIN_SUPPORT=OFF \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_DOCS=OFF \
    -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF \
    "${tool_flags[@]}" "${profile_flags[@]}"
driver_def="$build_dir/tools/llvm-driver/LLVMDriverTools.def"
echo "Multicall tools:"; sed -n 's/^LLVM_DRIVER_TOOL("\([^"]*\)".*/  \1/p' "$driver_def"
for needed in clang lld ar ranlib; do
    grep -q "^LLVM_DRIVER_TOOL(\"$needed\"" "$driver_def" ||
        { echo "build-slim-llvm.sh: the multicall binary would not include $needed" >&2; exit 1; }
done

cmake --build "$build_dir" --parallel "$jobs" --target llvm-driver clang-resource-headers

# The package: bin/llvm plus the tool names local-build.sh and clang itself look for (clang finds
# ld.lld next to its own real path for -fuse-ld=lld), and clang's builtin headers.
stage="$build_dir/package"
rm -rf "$stage"; mkdir -p "$stage/bin"
cp "$build_dir/bin/llvm" "$stage/bin/llvm"
strip "$stage/bin/llvm"
for name in clang-22 clang clang++ ld.lld lld llvm-ar llvm-ranlib; do ln -s llvm "$stage/bin/$name"; done
resource_dirs=("$build_dir"/lib/clang/*/)
[[ ${#resource_dirs[@]} -eq 1 && -d "${resource_dirs[0]}include" ]] ||
    { echo "build-slim-llvm.sh: expected one clang resource directory with include/" >&2; exit 1; }
resource_version=$(basename "${resource_dirs[0]}")
mkdir -p "$stage/lib/clang/$resource_version"
cp -a "${resource_dirs[0]}include" "$stage/lib/clang/$resource_version/include"
cp "$source_dir/llvm/LICENSE.TXT" "$stage/LICENSE.TXT"
printf 'LLVM %s (llvmorg-22.1.8), %s only, multicall (clang, lld, llvm-ar), %s\n' \
    "$expected_commit" "$llvm_target" "$flavour" > "$stage/SLIM-LLVM.txt"

# Smoke test straight from the package: compile and link C++ with -fuse-ld=lld, archive and index it.
test_dir=$(mktemp -d); trap 'rm -rf "$test_dir"' EXIT
printf '#include <vector>\n#include <cstdio>\nint f() { std::vector<int> v{1, 2}; return v[1]; }\nint main() { std::printf("%%d\\n", f()); }\n' > "$test_dir/t.cpp"
"$stage/bin/clang++" -std=c++20 -O2 -fuse-ld=lld "$test_dir/t.cpp" -o "$test_dir/t"
[[ "$("$test_dir/t")" == 2 ]] || { echo "build-slim-llvm.sh: the smoke test program printed the wrong result" >&2; exit 1; }
"$stage/bin/clang++" -std=c++20 -O2 -c "$test_dir/t.cpp" -o "$test_dir/t.o"
"$stage/bin/llvm-ar" rc "$test_dir/libt.a" "$test_dir/t.o"
"$stage/bin/llvm-ranlib" "$test_dir/libt.a"
"$stage/bin/clang" --version | head -n 1

tar --sort=name --owner=0 --group=0 --numeric-owner -C "$stage" -cf - . | xz -9e -T0 -c > "$output"
echo "Slim LLVM: $output ($(du -b "$output" | cut -f1) bytes), sha256 $(sha256sum "$output" | cut -d' ' -f1)"
