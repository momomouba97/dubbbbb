using System.Runtime.InteropServices;

namespace Dubbing.Infrastructure.Processes;

/// <summary>
/// Stable runtime-folder id (win-x64, linux-x64, osx-x64, osx-arm64).
/// RuntimeInformation.RuntimeIdentifier can return OS-versioned ids on older .NET runtimes
/// (for example "osx.11-x64"), which would not match the bundled runtimes/ folder names.
/// </summary>
public static class PlatformInfo
{
    public static string RuntimeId
    {
        get
        {
            string arch = RuntimeInformation.ProcessArchitecture switch
            {
                Architecture.Arm64 => "arm64",
                Architecture.X86 => "x86",
                Architecture.Arm => "arm",
                _ => "x64"
            };
            if (OperatingSystem.IsWindows()) return "win-" + arch;
            if (OperatingSystem.IsMacOS()) return "osx-" + arch;
            return "linux-" + arch;
        }
    }

    /// <summary>Intel Macs have no Metal path in the bundled runtimes: CPU only.</summary>
    public static bool IsIntelMac => OperatingSystem.IsMacOS() && RuntimeInformation.ProcessArchitecture == Architecture.X64;
}
