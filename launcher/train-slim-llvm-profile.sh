#!/usr/bin/env bash
# Turns an --instrumented build-slim-llvm.sh archive into the PGO profile for the final slim LLVM build.
# The training run is Prepare-NativePrebuilt.sh with the instrumented compiler: it compiles aurora, its
# dependencies and (on x86_64) the game-independent runtime with the game build's own flags, so the
# profile follows the code paths a player's build takes. No game code is involved.
#
#   bash launcher/train-slim-llvm-profile.sh --archive FILE.tar.xz --profile-dir DIR --arch ARCH
#       --output FILE.profdata [--profdata llvm-profdata] [--work-dir DIR]
# --profile-dir must be the one the instrumented build was configured with: the path is compiled into it.
# --profdata must read the raw profiles of the host compiler that built the instrumented archive.
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
workspace=$(cd "$script_dir/.." && pwd)
archive=""; profile_dir=""; arch=""; output=""; profdata=llvm-profdata; work=""
require_value() {
    if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then echo "train-slim-llvm-profile.sh: $1 requires a value" >&2; exit 1; fi
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --archive) require_value "$@"; archive=$2; shift 2 ;;
        --profile-dir) require_value "$@"; profile_dir=$2; shift 2 ;;
        --arch) require_value "$@"; arch=$2; shift 2 ;;
        --output) require_value "$@"; output=$2; shift 2 ;;
        --profdata) require_value "$@"; profdata=$2; shift 2 ;;
        --work-dir) require_value "$@"; work=$2; shift 2 ;;
        -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
        *) echo "train-slim-llvm-profile.sh: unknown argument: $1" >&2; exit 1 ;;
    esac
done
[[ -n "$archive" && -n "$profile_dir" && -n "$arch" && -n "$output" ]] ||
    { echo "train-slim-llvm-profile.sh: --archive, --profile-dir, --arch and --output are required" >&2; exit 1; }
archive=$(cd "$(dirname "$archive")" && pwd)/$(basename "$archive")
: "${work:=$workspace/launcher/artifacts/slim-llvm-training-$arch}"
rm -rf "$work"; mkdir -p "$work"; work=$(cd "$work" && pwd)

# The instrumented compiler staged with CMake and Ninja exactly as the release toolchain is.
OPUC_SLIM_LLVM_ARCHIVE="$archive" bash "$script_dir/prepare-portable-tools.sh" --arch "$arch" --destination "$work/portable-tools"
# Only the training run's profiles count, not the staging smoke tests.
rm -rf "$profile_dir"; mkdir -p "$profile_dir"; profile_dir=$(cd "$profile_dir" && pwd)

bash "$script_dir/Prepare-NativePrebuilt.sh" --arch "$arch" --toolchain-dir "$work/portable-tools/toolchain-$arch" \
    --output-dir "$work/native-prebuilt" --stage-dir "$work/stage"

shopt -s nullglob
raw=("$profile_dir"/*.profraw)
(( ${#raw[@]} > 0 )) || { echo "train-slim-llvm-profile.sh: the training run wrote no .profraw files into $profile_dir" >&2; exit 1; }
mkdir -p "$(dirname "$output")"
"$profdata" merge -output="$output" "$profile_dir"
echo "Profile: $output ($(du -b "$output" | cut -f1) bytes from ${#raw[@]} raw files)"
