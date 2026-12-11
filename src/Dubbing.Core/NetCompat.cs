using System.Security.Cryptography;

/// <summary>
/// Tiny shims for APIs that exist in .NET 8/9 but not in .NET 7 (the newest runtime that runs on macOS 11 Big Sur).
/// </summary>
public static class NetCompat
{
    public static string HexLower(byte[] data) => Convert.ToHexString(data).ToLowerInvariant();

    public static void ThrowIfNullOrWhiteSpace(string? value, string? paramName = null)
    {
        if (string.IsNullOrWhiteSpace(value))
            throw new ArgumentException("The value cannot be null, empty or whitespace.", paramName);
    }
}
