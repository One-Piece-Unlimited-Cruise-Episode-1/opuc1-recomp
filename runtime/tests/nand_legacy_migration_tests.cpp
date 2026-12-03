#include "runtime_config.h"
#include "nand_legacy_migration.h"

#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <string>

namespace fs = std::filesystem;

namespace {
void Require(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message);
}

void WriteFile(const fs::path& path, const std::string& text) {
    fs::create_directories(path.parent_path());
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    out << text;
}

std::string ReadFile(const fs::path& path) {
    std::ifstream in(path, std::ios::binary);
    return std::string(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
}

const fs::path kUc1Save = fs::path("title") / "00010000" / "524f5550" / "data" / "share" / "system.bin";
const fs::path kUc2Save = fs::path("title") / "00010000" / "52495550" / "data" / "share" / "system.bin";
const fs::path kSysconf = fs::path("shared2") / "sys" / "SYSCONF";
} // namespace

int main() {
    try {
        // The shared NAND folder is a sibling of the per-episode folder, under the same per-user data root.
        const fs::path episode = RuntimeConfigFile::PerUserDataDirectory(RuntimeConfigFile::kApplicationDirectoryName);
        const fs::path shared = RuntimeConfigFile::PerUserDataDirectory(RuntimeConfigFile::kSharedDataDirectoryName);
        Require(shared.filename() == "One Piece Unlimited Recompilation", "shared folder name changed");
        Require(shared.parent_path() == episode.parent_path(), "shared folder is not beside the episode folder");
        Require(shared != episode, "shared folder must differ from the episode folder");
        if (RuntimeConfigFile::PortableRootDirectory()) {
            Require(RuntimeConfigFile::SharedDataDirectory() == RuntimeConfigFile::ApplicationDataDirectory(),
                    "a portable installation must keep its NAND in UserData");
        } else {
            Require(RuntimeConfigFile::SharedDataDirectory() == shared, "managed NAND parent is not the shared folder");
        }

        const fs::path root = fs::temp_directory_path() / "opuc_nand_legacy_migration_tests";
        std::error_code ec;
        fs::remove_all(root, ec);
        const fs::path sharedNand = root / "One Piece Unlimited Recompilation" / "NAND";
        const fs::path ep1Nand = root / "Episode 1" / "NAND";
        const fs::path ep2Nand = root / "Episode 2" / "NAND";

        // No old NAND: nothing happens.
        auto none = RuntimeNandMigration::MergeLegacyNand(root / "missing" / "NAND", sharedNand);
        Require(!none.attempted, "a missing old NAND must not be migrated");
        // The same directory (portable layout) is never migrated onto itself.
        WriteFile(sharedNand / "marker", "x");
        Require(!RuntimeNandMigration::MergeLegacyNand(sharedNand, sharedNand).attempted,
                "a NAND must not migrate onto itself");
        fs::remove_all(sharedNand);

        // First episode moves into an empty shared NAND.
        WriteFile(ep1Nand / kUc1Save, "uc1-save");
        WriteFile(ep1Nand / kSysconf, "sysconf-from-ep1");
        auto first = RuntimeNandMigration::MergeLegacyNand(ep1Nand, sharedNand);
        Require(first.attempted && first.error.empty() && first.renameError.empty(), "first merge failed");
        Require(first.copied == 2 && first.kept == 0, "first merge copied the wrong number of files");
        Require(ReadFile(sharedNand / kUc1Save) == "uc1-save", "Episode 1 save not in the shared NAND");
        Require(!fs::exists(ep1Nand) && fs::exists(root / "Episode 1" / "NAND.migrated" / kUc1Save),
                "old NAND not kept as NAND.migrated");

        // Second episode merges: its save is added, the shared SYSCONF is kept.
        WriteFile(ep2Nand / kUc2Save, "uc2-save");
        WriteFile(ep2Nand / kSysconf, "sysconf-from-ep2");
        auto second = RuntimeNandMigration::MergeLegacyNand(ep2Nand, sharedNand);
        Require(second.attempted && second.error.empty() && second.renameError.empty(), "second merge failed");
        Require(second.copied == 1 && second.kept == 1, "second merge copied the wrong number of files");
        Require(ReadFile(sharedNand / kUc2Save) == "uc2-save", "Episode 2 save not in the shared NAND");
        Require(ReadFile(sharedNand / kUc1Save) == "uc1-save", "Episode 1 save was touched");
        Require(ReadFile(sharedNand / kSysconf) == "sysconf-from-ep1", "an existing shared file was overwritten");
        Require(ReadFile(root / "Episode 2" / "NAND.migrated" / kSysconf) == "sysconf-from-ep2",
                "the old copy of a kept file was lost");

        // A taken NAND.migrated name gets a numbered one.
        WriteFile(ep1Nand / "extra.bin", "extra");
        auto third = RuntimeNandMigration::MergeLegacyNand(ep1Nand, sharedNand);
        Require(third.error.empty() && third.backup.filename() == "NAND.migrated.2", "numbered backup name not used");
        Require(ReadFile(sharedNand / "extra.bin") == "extra", "third merge did not copy");

        // No temporary files are left behind.
        for (const auto& entry : fs::recursive_directory_iterator(sharedNand)) {
            Require(entry.path().extension() != ".migrating", "a temporary .migrating file was left");
        }

        fs::remove_all(root, ec);
    } catch (const std::exception& error) {
        std::cerr << "nand_legacy_migration_tests: " << error.what() << '\n';
        return 1;
    }
    return 0;
}
