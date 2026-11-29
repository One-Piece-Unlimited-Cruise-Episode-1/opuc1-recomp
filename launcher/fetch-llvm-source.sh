#!/usr/bin/env bash
# Fetches llvmorg-22.1.8 into DIR as a shallow, sparse checkout of what build-slim-llvm.sh compiles
# (llvm, clang, lld, cmake, third-party, libunwind's headers; no tests or docs), and checks the commit
# it pins. Works in Git Bash on Windows too (long paths on).
#   bash launcher/fetch-llvm-source.sh DIR
set -euo pipefail
[[ $# -eq 1 ]] || { echo "Usage: fetch-llvm-source.sh DIR" >&2; exit 1; }
tag=llvmorg-22.1.8
commit=ca7933e47d3a3451d81e72ac174dcb5aa28b59d1
dir=$1
if [[ -d "$dir/.git" ]] && [[ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" == "$commit" ]]; then
    echo "fetch-llvm-source.sh: $dir is already at $tag"
    exit 0
fi
rm -rf "$dir"
mkdir -p "$dir"
# Everything runs inside DIR: the sparse patterns below start with a slash, which Git Bash would turn into
# Windows paths unless MSYS_NO_PATHCONV is set, and that setting would also stop it converting DIR itself.
cd "$dir"
export MSYS_NO_PATHCONV=1
git init -q .
git config core.longpaths true
git remote add origin https://github.com/llvm/llvm-project.git
# libunwind/include: lld's Mach-O port (always built with lld) includes mach-o/compact_unwind_encoding.h
# from there (lld/MachO/CMakeLists.txt). llvm-mingw happens to ship that header; Ubuntu's clang does not.
git sparse-checkout set --no-cone '/llvm/' '!/llvm/test/' '!/llvm/unittests/' '!/llvm/docs/' \
    '/clang/' '!/clang/test/' '!/clang/unittests/' '!/clang/docs/' '/lld/' '!/lld/test/' '/cmake/' '/third-party/' \
    '/libunwind/include/'
git fetch -q --depth 1 origin tag "$tag"
git checkout -q "$tag"
actual=$(git rev-parse HEAD)
[[ "$actual" == "$commit" ]] || { echo "fetch-llvm-source.sh: $tag is $actual, expected $commit" >&2; exit 1; }
[[ -f libunwind/include/mach-o/compact_unwind_encoding.h ]] ||
    { echo "fetch-llvm-source.sh: the sparse checkout is missing libunwind/include" >&2; exit 1; }
echo "fetch-llvm-source.sh: $dir at $tag ($commit)"
