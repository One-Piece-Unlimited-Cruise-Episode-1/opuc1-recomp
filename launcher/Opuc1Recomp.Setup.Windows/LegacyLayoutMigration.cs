using Opuc1Recomp.Setup.Common;

namespace Opuc1Recomp.Setup.Windows;

/// <summary>
/// Moves an installation of 0.9.x and earlier (<c>Game\</c> and <c>GameAssets\</c> side by side) to the current layout
/// (<c>game\</c> with the extracted disc in <c>game\assets\</c>). Only renames on the install volume: the disc is
/// never copied or extracted again. Each step is a single rename, so an interrupted migration is finished by the next
/// one. Call while holding <see cref="InstallOperationLock"/>.
/// </summary>
internal static class LegacyLayoutMigration
{
    /// <summary>The intermediate name of the two-step case-only rename <c>Game</c> to <c>game</c>.</summary>
    internal const string CaseRenameDirectoryName = ".opuc1-game-rename";

    public static bool Migrate(Installation installation, IInstallReporter reporter)
    {
        var root = installation.Root;
        if (!Directory.Exists(root)) return false;

        var changed = NormalizeGameDirectoryName(installation, reporter);
        changed |= MoveLegacyAssets(installation, reporter);
        if (changed) RepointDvdRoot(root, reporter);
        return changed;
    }

    /// <summary>
    /// Windows paths ignore case, so <c>Game</c> already answers to <c>game</c>; the rename only changes what the
    /// user sees. It goes through an intermediate name because a case-only rename is not portable.
    /// </summary>
    private static bool NormalizeGameDirectoryName(Installation installation, IInstallReporter reporter)
    {
        var root = installation.Root;
        var intermediate = Path.Combine(root, CaseRenameDirectoryName);
        var changed = false;
        if (Directory.Exists(intermediate))
        {
            if (Directory.Exists(installation.GameDirectory))
                throw new IOException(
                    $"Both {installation.GameDirectory} and the interrupted rename {intermediate} exist. Remove the " +
                    "one that does not hold the game and run setup again.");
            Directory.Move(intermediate, installation.GameDirectory);
            changed = true;
        }

        var actual = new DirectoryInfo(root).EnumerateDirectories(InstalledLayout.GameDirectoryName)
            .FirstOrDefault();
        if (actual is null || actual.Name.Equals(InstalledLayout.GameDirectoryName, StringComparison.Ordinal))
            return changed;

        RunningProductGuard.EnsureProductsNotRunning(root);
        reporter.Diagnostic($"Renaming {actual.FullName} to {InstalledLayout.GameDirectoryName}.");
        Directory.Move(actual.FullName, intermediate);
        Directory.Move(intermediate, installation.GameDirectory);
        return true;
    }

    private static bool MoveLegacyAssets(Installation installation, IInstallReporter reporter)
    {
        var root = installation.Root;
        var legacy = InstalledLayout.LegacyGameAssets(root);
        if (!Directory.Exists(legacy)) return false;

        if (!Directory.Exists(installation.GameAssetsDirectory))
        {
            reporter.Diagnostic($"Moving the extracted disc from {legacy} to {installation.GameAssetsDirectory}.");
            Directory.CreateDirectory(installation.GameDirectory);
            Directory.Move(legacy, installation.GameAssetsDirectory);
            return true;
        }

        // Both exist only if an earlier migration was interrupted after a new extraction was published. The current
        // location wins; whether it is complete is checked by the caller like any other installed disc.
        reporter.Diagnostic($"Removing {legacy}: the extracted disc already lives in {installation.GameAssetsDirectory}.");
        using var trash = InstallScratchSpace.CreateInsideInstall(root, reporter);
        Directory.Move(legacy, Path.Combine(trash.Root, InstalledLayout.LegacyGameAssetsDirectoryName));
        return true;
    }

    /// <summary>A <c>dvd_root</c> this installation wrote for the old layout now names a folder that is gone.</summary>
    private static void RepointDvdRoot(string root, IInstallReporter reporter)
    {
        var configPath = RuntimeConfiguration.ResolveConfigPath(root);
        if (!File.Exists(configPath)) return;
        var configured = RuntimeConfiguration.GetResolvedPath(configPath, "dvd_root");
        if (configured is null || !FileSystemUtilities.PathsEqual(configured, InstalledLayout.LegacyGameData(root)))
            return;
        reporter.Diagnostic($"Pointing dvd_root in {configPath} at {InstalledLayout.GameData(root)}.");
        RuntimeConfiguration.SetDvdRoot(configPath, InstalledLayout.GameData(root));
    }
}
