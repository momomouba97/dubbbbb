using System.Security.Cryptography;

namespace Dubbing.Application.Media;

public static class ContentFingerprint
{
    public static async Task<string> ComputeAsync(string path, CancellationToken cancellationToken)
    {
        await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read,
            131072, FileOptions.Asynchronous | FileOptions.SequentialScan);
        return NetCompat.HexLower(await SHA256.HashDataAsync(stream, cancellationToken));
    }
}
