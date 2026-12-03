# launcher: setup and launcher

The setup program for **One Piece: Unlimited Recompilation Episode 1**. A player runs one file; it checks their own
One Piece Unlimited Cruise Episode 1 disc image (PAL `ROUPAF`), extracts it, translates and compiles the game on
their machine with a bundled toolchain, installs it, and from then on launches it.

The setup carries no game code and no game data. The release payload is the toolchain and the source tree only;
`Test-PayloadBoundary.ps1` fails the release build if a DOL, disc file, translated output or game asset gets into it.

This is the repurposed setup of the upstream project (see [Credits](#credits)): everything specific to the upstream
game (its mod profile, online payload, REL module, other regions and graphical-frontend contract) is gone, it
installs one product, and it has a guided mode of its own.

## What a player does

**Windows.** Download `opuc1-recomp-setup.exe` and double-click it. It asks for the disc image (file dialog; ISO, WBFS,
RVZ, WIA, GCZ, CISO, GCM), copies the Wii `SYSCONF` from the Dolphin user folder if there is one (optional), confirms the install
folder (`%LOCALAPPDATA%\Programs\One Piece Unlimited Recompilation Episode 1`), installs, and offers to start the game.
It adds a desktop and Start menu shortcut and an Apps & features entry. Running the shortcut, or the installed
`opuc1-recomp-setup.exe`, starts the game (its console window stays open while the game runs; closing it ends the
game); if the installation needs a rebuild it says why and rebuilds first.
Running a newer downloaded setup updates the installation (the disc image is asked for again).

**Linux.** `opuc1-recomp-setup-x86_64.AppImage` / `-aarch64.AppImage`, same flow in the terminal.
**macOS.** `opuc1-recomp-setup.pkg` installs a setup app that runs the same flow in Terminal.

The game reads the Wii system settings (`SYSCONF`, NAND `/shared2/sys/SYSCONF`) during boot. It also starts without
one, so this is optional: setup copies yours once into the NAND the runtime uses (from `--sysconf`, or found in a
Dolphin user folder) and never overwrites it afterwards. That NAND is the one both episodes share
(`%LOCALAPPDATA%\One Piece Unlimited Recompilation\NAND`), so Episode 2 finds the Episode 1 save; Config.toml stays
in the episode's own folder.

## Command line (Windows)

```
opuc1-recomp-setup.exe                         guided install, update or launch
  --silent --game <image> [--install-dir <dir>] [--sysconf <file>] [--portable]
           [--keep-build-files | --remove-build-files] [--progress-json]
  --verify-inputs --game <image> [--progress-json]
  --check-products [--install-dir <dir>] [--progress-json]     exit 2 = rebuild needed
  --repair-products --install-dir <dir> [--sysconf <file>] [--progress-json]
  --launch [--install-dir <dir>]
  --uninstall --install-dir <dir>  |  --silent-uninstall --install-dir <dir>
  --self-test | --version | --help
```

`--progress-json` writes one JSON object per line to stdout (`progress` lines, then exactly one `result` line);
diagnostics go to stderr. `--check-products` prints a `products` line with `game.status` one of `absent`, `current`,
`toolkit-changed`, `blocked`, `broken`. `--portable` makes the parent of `--install-dir` a portable root
(`portable.txt` + `UserData\`), so Config.toml, NAND, cache and logs stay beside the installation.

## Installed layout

```
<install>\opuc1-recomp-setup.exe     the launcher (shortcut target) and uninstaller
<install>\game\opuc1-recomp.exe      the compiled game, its DLLs, dsp_coef.bin, build-fingerprint.json
<install>\game\assets\DATA\          the extracted disc (the runtime's dvd_root)
<install>\Toolkit\                   translator, LLVM-MinGW, CMake, Ninja, nodtool          (only if kept)
<install>\BuildWorkspace\            runtime and aurora sources, pinned dependencies, caches (only if kept)
<install>\install-state.json, toolkit-state.json, payload-manifest.json, licenses\
```

`Toolkit\` and `BuildWorkspace\` are needed only while setup compiles the game. The guided setup asks whether to keep
them (default: no; `--keep-build-files` on the command line); otherwise they are removed once the game is current, and
`install-state.json` records `BuildFilesRemoved`. Such an installation launches and passes `--check-products` against
the toolkit identity recorded in `toolkit-state.json`, but cannot rebuild in place: a damaged game or a new release
needs the downloaded setup and the disc image again. Without `[paths] dvd_root` in Config.toml the runtime falls back
to `assets\DATA` beside its executable. Setup moves an installation of the 0.9.x layout (`Game\` + `GameAssets\`) to
this one by renaming, without extracting the disc again.

Every product records what it was built from (`build-fingerprint.json`: toolkit identity, main.dol SHA-256,
executable SHA-256). A launch checks that chain; a newer setup or a damaged file leads to a rebuild instead of a
silently stale game.

## Building the installers

Windows (needs the .NET 11 SDK and Visual Studio with the "Desktop development with C++" workload, which Native AOT
links with and which also provides the VC++ runtime DLLs unless `-VcRuntimeDirectory` is given):

```powershell
powershell -ExecutionPolicy Bypass -File launcher/Build-Installer.ps1
```

The first run downloads the pinned portable toolchain (`Prepare-PortableTools.ps1`) and dependency sources
(`Prepare-Dependencies.ps1`) into `launcher/artifacts/`, builds the precompiled aurora/third-party/runtime package
(`Prepare-NativePrebuilt.ps1`), publishes the setup host and the translator, stages the payload, runs the boundary
and dependency audits and writes `launcher/dist/opuc1-recomp-setup.exe`. The setup host and the translator are Native AOT
executables; the payload leaves out the parts of the toolchain the build never uses (`PayloadPruning.ps1`) and carries
no second copy of the host. Dependencies ship as headers and license files only: every installation links the
precompiled package, so it never compiles a dependency (a damaged package stops the build and asks for a reinstall
instead of trying a from-source build). The MinGW headers and libraries are cut down to what a game build reads:
`Test-PayloadBuild.ps1` builds the product from the staged payload with a synthetic DOL for both CPU profiles,
recording every toolkit file the configure checks, compiles and links read, and after the cut builds again as the
release gate. It is packed by the host itself (`--pack-payload`) as xz-compressed tar parts with repeated
files stored once, which needs `xz.exe` on the build machine (Git for Windows ships one; or pass `-XzPath`). The setup
decodes xz on its own (`XzDecoderStream.cs`), so players need nothing installed, and the build ends by unpacking the
finished exe and comparing it with the staged payload byte for byte (`--verify-payload`). Linux: `bash launcher/build-appimage.sh` (also needs `clang` and `zlib1g-dev` for Native AOT).
The AppImage holds only the setup binary and `payload.tar.xz` (toolchain, precompiled package, translator, nodtool,
workspace sources as one xz stream); AppRun unpacks it once per version with `opuc1-recomp-setup unpack-payload`
into `~/.local/share/One Piece Unlimited Recompilation Episode 1/workspace`.
macOS: `launcher/macos/build-setup-pkg.command` (see the script header for the inputs). The setup is packed once as
an xz tar: the `.run` is `setup-run-header.sh` followed by it, and the `.pkg`'s app carries it as
`Resources/bundle.tar.xz`, which `app-launch.command` unpacks on first start into the same
`~/Library/Application Support/.../Setup/<version>` folder the `.run` uses.

### The slim LLVM (Linux)

The setups compile the game with clang on the player's machine, and the compiler is most of their size. The
AppImages bundle this project's own LLVM 22.1.8 (`llvmorg-22.1.8`, the commit llvm-mingw 20260616 is built from):
`build-slim-llvm.sh` builds it with only the host architecture's back end, clang, lld and llvm-ar/ranlib as one
multicall binary (`bin/llvm`, the tool names are symlinks), ThinLTO and PGO (`train-slim-llvm-profile.sh` trains
an instrumented x86_64 build on `Prepare-NativePrebuilt.sh`, no game code; aarch64 reuses that profile, because
training an instrumented aarch64 compiler hung in an SDL3 compiler check). The official release it replaced carried
every back end and linked clang, lld and llvm-ar statically each on its own.
`.github/workflows/toolchain.yml` builds both archives and publishes them as a `toolchain-*` prerelease of this
repository when such a tag is pushed; `prepare-portable-tools.sh` pins each by URL and SHA-256, and
`OPUC_SLIM_LLVM_ARCHIVE=<file>` tries a local build instead.

Windows keeps llvm-mingw's own compiler. An x86-only build of the same commit in llvm-mingw's layout, ThinLTO plus a
PGO profile trained on `Test-Recompilation.ps1`, compiled the translated game byte-identically and as fast, but
its `libLLVM-22.dll` + `libclang-cpp.dll` were 30.0 MiB compressed against llvm-mingw's 28.5 MiB (without PGO:
29.0 MiB and a fifth slower), so it would have made the setup larger (measured 2026-11-29).

`opuc1-recomp-setup.exe --self-test` runs the host's self-tests (no game data needed).
`Test-PinnedFacts.ps1` checks the facts the scripts and the C# host both carry (game id, entry point, dependency
list, build step ids).

## Source layout

| Path | What |
|---|---|
| `Opuc1Recomp.Setup.Common/` | shared by all hosts: runtime Config.toml editing, portable root, progress protocol, nodtool, product icon from the save banner, SYSCONF seeding, names |
| `Opuc1Recomp.Setup.Windows/` | Windows host: guided setup, install/repair/uninstall transactions, launch, self-tests |
| `Opuc1Recomp.Setup.Linux/` | Linux and macOS host |
| `Opuc1Recomp.Setup.Common.Cli/` | packaging-time helper that fetches the pinned nodtool |
| `LocalBuild.ps1`, `NativeBuildFlags.ps1` | the translate-and-compile run inside an installation (Windows) |
| `local-build.sh`, `local-build-macos.command` | the same for Linux and macOS |
| `Build-Installer.ps1`, `PayloadPruning.ps1`, `build-appimage.sh`, `macos/` | release packaging (`PayloadPruning.ps1`: what the Windows payload leaves out) |
| `Prepare-*.ps1`, `Prepare-NativePrebuilt.sh`, `prepare-portable-tools.sh` | pinned toolchain, dependencies, precompiled package |
| `build-slim-llvm.sh`, `train-slim-llvm-profile.sh`, `fetch-llvm-source.sh` | the single-architecture LLVM the AppImages bundle (`toolchain.yml`) |
| `Test-*.ps1`, `Test-*.sh` | release audits |

## Credits

Based on the `Launcher/` setup of [WiiCompiled](https://github.com/patchzyy/wiicompiled) (GPL-3.0) at the commit the
rest of this repository is based on (`a170c80`, identical to release 0.9.5 apart from the version number).
