#pragma once

#include "runtime_config.h"
#include "guest_abi/guest_region.h"
#include "nand_legacy_migration.h"
#include "nand_settings.h"
#include "runtime_log.h"
#include "system_bridge.h"

#include <cstdlib>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <optional>
#include <string>
#include <string_view>

namespace RuntimeNandPath {

inline std::optional<std::filesystem::path> ExistingDirectory(const std::filesystem::path& path) {
    std::error_code ec;
    if (!path.empty() && std::filesystem::is_directory(path, ec) && !ec) {
        return path;
    }
    return std::nullopt;
}

[[noreturn]] inline void FailNandRoot(const char* message, const std::filesystem::path& path = {}) {
    if (path.empty()) {
        RT_LOGF(RT_TAG_NAND, "ERROR: %s\n", message);
    } else {
        RT_LOGF(RT_TAG_NAND, "ERROR: %s: %s\n", message,
                RuntimeConfigFile::PathToUtf8(path).c_str());
    }
    RT_LOGF(RT_TAG_NAND, "Set [paths] nand_root in Config.toml.\n");
    std::string details = message ? message : "The configured NAND could not be initialized.";
    if (!path.empty()) {
        details += "\n\nPath: ";
        details += RuntimeConfigFile::PathToUtf8(path);
    }
    details += "\n\nSet [paths] nand_root in Config.toml and try again.";
    // Same fatal idiom as the DVD and OS paths: crash artifacts first so the run
    // folder always has them, then a non-zero exit code, the popup, and the
    // "already reported" latch so the atexit handler does not stack a second
    // generic report on top of this one.
    RuntimeCrash::WriteCrashArtifacts("nand_root", details);
    SetRuntimeExitCode(EXIT_FAILURE);
    ShowRuntimeFatalPopup("NAND initialization failed", details);
    MarkFatalErrorReported();
    std::exit(EXIT_FAILURE);
}

inline std::filesystem::path ResolveConfiguredPath(const std::string& value) {
    return RuntimeConfigFile::ResolveRelativeToConfig(value);
}

// The managed NAND is shared by every One Piece Unlimited Recompilation episode (runtime_config.h
// kSharedDataDirectoryName), so the second game finds the first game's save on it. A portable
// installation keeps its own in UserData.
inline std::filesystem::path ManagedNandRootPath() {
    return RuntimeConfigFile::SharedDataDirectory() / "NAND";
}

// Where the managed NAND was before the episodes shared one: beside this episode's Config.toml.
inline std::filesystem::path LegacyManagedNandRootPath() {
    return RuntimeConfigFile::ApplicationDataDirectory() / "NAND";
}

inline void MigrateLegacyManagedNand(const std::filesystem::path& root) {
    const std::filesystem::path legacy = LegacyManagedNandRootPath();
    const RuntimeNandMigration::Result result = RuntimeNandMigration::MergeLegacyNand(legacy, root);
    if (!result.attempted) {
        return;
    }
    if (!result.error.empty()) {
        // Starting without the old saves would let the game create a new one over the move; stop instead.
        const std::string message = "Unable to move the NAND to the shared folder (" + result.error +
                                    "). Your saves are still in the old NAND folder";
        FailNandRoot(message.c_str(), legacy);
    }
    RT_LOG(RT_TAG_NAND) << "moved NAND " << RuntimeConfigFile::PathToUtf8(legacy) << " into the shared NAND ("
                        << result.copied << " files copied, " << result.kept << " already there)" << std::endl;
    if (!result.renameError.empty()) {
        RT_LOG(RT_TAG_NAND) << "WARNING: the old NAND folder could not be renamed (" << result.renameError
                            << "); the move runs again at the next start and copies only missing files"
                            << std::endl;
    } else {
        RT_LOG(RT_TAG_NAND) << "old NAND kept as " << RuntimeConfigFile::PathToUtf8(result.backup) << std::endl;
    }
}

inline std::filesystem::path CreateManagedNandRoot() {
    const std::filesystem::path root = ManagedNandRootPath();
    std::error_code ec;
    std::filesystem::create_directories(root, ec);
    if (ec || !std::filesystem::is_directory(root, ec)) {
        FailNandRoot("Unable to create managed NAND root", root);
    }
    MigrateLegacyManagedNand(root);

    const auto marker = root / ".mkw_recompiled_managed_nand";
    ec.clear();
    if (!std::filesystem::exists(marker, ec)) {
        std::ofstream markerFile(marker, std::ios::trunc);
        if (!markerFile) {
            FailNandRoot("Managed NAND root is not writable", root);
        }
        markerFile << "version=1\n";
        markerFile.close();
        if (!markerFile) {
            FailNandRoot("Unable to finish managed NAND initialization", root);
        }
    }

    RT_LOG(RT_TAG_NAND) << "using managed NAND root: " << RuntimeConfigFile::PathToUtf8(root)
                        << std::endl;
    return root;
}

inline std::filesystem::path ResolveNandRootPath() {
    const std::string configPath = RuntimeConfigFile::NandRoot();
    if (!configPath.empty()) {
        const auto path = ResolveConfiguredPath(configPath);
        if (auto existing = ExistingDirectory(path)) {
            return *existing;
        }
        FailNandRoot("Configured NAND root is not an existing directory", path);
    }
    return CreateManagedNandRoot();
}

inline std::filesystem::path DiscoverNandRootPath() {
    static const auto root = [] {
        const auto resolved = ResolveNandRootPath();
        std::string error;
        const auto& facts = ::GuestRegion::CurrentFacts();
        if (!RuntimeNandSettings::Ensure(resolved, error,
                {facts.area, facts.model, facts.productCode, facts.video, facts.gameRegion})) {
            FailNandRoot(error.c_str(), RuntimeNandSettings::FilePath(resolved));
        }
        return resolved;
    }();
    return root;
}

} // namespace RuntimeNandPath
