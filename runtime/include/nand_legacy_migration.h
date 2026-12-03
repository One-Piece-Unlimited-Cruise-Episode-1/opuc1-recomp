#pragma once

// Moves a NAND from the per-episode folder (<per-user data>/<kApplicationDirectoryName>/NAND, the managed
// NAND before the episodes shared one) into the shared managed NAND
// (<per-user data>/<kSharedDataDirectoryName>/NAND, runtime_config.h).
//
// Every regular file of the old tree that the shared tree does not have yet is copied; a file the shared tree
// already has is kept as it is, never overwritten. This is what lets two old NANDs (one per episode) merge:
// each brings its own /title/00010000/<game> save, and the system files both have (SYSCONF, setting.txt) come
// from whichever was moved first. Once every file is in place the old directory is renamed to NAND.migrated
// (NAND.migrated.2, ... if taken), so the move runs once and the old files stay as a backup.
//
// Header-only and free of runtime dependencies so tests/nand_legacy_migration_tests.cpp can drive it.

#include <cstddef>
#include <filesystem>
#include <string>
#include <system_error>

namespace RuntimeNandMigration {

struct Result {
    bool attempted = false;        // the old directory existed and is not the shared one
    std::size_t copied = 0;        // files copied into the shared tree
    std::size_t kept = 0;          // files the shared tree already had (left untouched)
    std::filesystem::path backup;  // where the old directory was renamed to; empty when the rename failed
    std::string error;             // non-empty: copying stopped; the old directory was left in place
    std::string renameError;       // non-empty: every file was copied, but the old directory could not be renamed
};

inline bool SamePath(const std::filesystem::path& a, const std::filesystem::path& b) {
    std::error_code ec;
    if (std::filesystem::equivalent(a, b, ec) && !ec) {
        return true;
    }
    return a.lexically_normal() == b.lexically_normal();
}

inline std::filesystem::path FreeBackupPath(const std::filesystem::path& legacy) {
    std::filesystem::path base = legacy.lexically_normal();
    if (!base.has_filename()) {
        base = base.parent_path();  // "NAND/" -> "NAND"
    }
    base += ".migrated";
    std::error_code ec;
    if (!std::filesystem::exists(base, ec)) {
        return base;
    }
    for (int index = 2; index < 1000; ++index) {
        std::filesystem::path candidate = base;
        candidate += "." + std::to_string(index);
        ec.clear();
        if (!std::filesystem::exists(candidate, ec)) {
            return candidate;
        }
    }
    return {};
}

inline Result MergeLegacyNand(const std::filesystem::path& legacy, const std::filesystem::path& shared) {
    namespace fs = std::filesystem;
    Result result;
    std::error_code ec;
    if (legacy.empty() || !fs::is_directory(legacy, ec) || SamePath(legacy, shared)) {
        return result;
    }
    result.attempted = true;

    fs::create_directories(shared, ec);
    if (ec) {
        result.error = "cannot create the shared NAND directory: " + ec.message();
        return result;
    }

    fs::recursive_directory_iterator it(legacy, fs::directory_options::skip_permission_denied, ec);
    if (ec) {
        result.error = "cannot read the old NAND directory: " + ec.message();
        return result;
    }
    for (const fs::recursive_directory_iterator end; it != end; it.increment(ec)) {
        if (ec) {
            result.error = "cannot read the old NAND directory: " + ec.message();
            return result;
        }
        const fs::directory_entry& entry = *it;
        const fs::path relative = entry.path().lexically_relative(legacy);
        const fs::path target = shared / relative;
        std::error_code entryError;
        if (entry.is_directory(entryError)) {
            fs::create_directories(target, entryError);
            if (entryError) {
                result.error = "cannot create a directory in the shared NAND: " + entryError.message();
                return result;
            }
            continue;
        }
        if (!entry.is_regular_file(entryError)) {
            continue;  // links and special files are not part of a NAND
        }
        if (fs::exists(target, entryError)) {
            ++result.kept;
            continue;
        }
        // Copy beside the target, then rename: a crash never leaves a half-written save file in the shared NAND.
        fs::path temporary = target;
        temporary += ".migrating";
        fs::copy_file(entry.path(), temporary, fs::copy_options::overwrite_existing, entryError);
        if (!entryError) {
            fs::rename(temporary, target, entryError);
        }
        if (entryError) {
            std::error_code ignored;
            fs::remove(temporary, ignored);
            result.error = "cannot copy a file into the shared NAND: " + entryError.message();
            return result;
        }
        ++result.copied;
    }

    const fs::path backup = FreeBackupPath(legacy);
    if (backup.empty()) {
        result.renameError = "no free NAND.migrated name";
        return result;
    }
    fs::rename(legacy, backup, ec);
    if (ec) {
        result.renameError = ec.message();
        return result;
    }
    result.backup = backup;
    return result;
}

} // namespace RuntimeNandMigration
