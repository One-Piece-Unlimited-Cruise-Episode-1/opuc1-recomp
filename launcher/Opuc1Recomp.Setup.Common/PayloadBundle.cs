using System.Formats.Tar;

namespace Opuc1Recomp.Setup.Common;

/// <summary>
/// Unpacks a setup payload bundle: one pax tar compressed as one xz stream (<c>xz [--x86] --lzma2=preset=9e</c>).
/// The Linux AppImage carries its toolchain, precompiled package, tools and workspace snapshot this way
/// (launcher/build-appimage.sh) and AppRun unpacks it once per version with <c>unpack-payload</c>, so nothing but
/// this setup binary has to be read from the AppImage's own squashfs. The xz checks and index are verified to the
/// end of the stream, so a damaged download stops here instead of leaving silently wrong files.
/// </summary>
internal static class PayloadBundle
{
    /// <summary>
    /// Extracts <paramref name="bundlePath"/> into <paramref name="destination"/>, which must not exist yet or be
    /// empty. Regular files keep their recorded mode and modification time; symbolic links are recreated. Entries that
    /// would land outside <paramref name="destination"/>, or links that point outside it, are refused by
    /// <see cref="TarFile.ExtractToDirectory(Stream, string, bool)"/>.
    /// </summary>
    public static void Extract(string bundlePath, string destination)
    {
        destination = Path.GetFullPath(destination);
        if (Directory.Exists(destination) && Directory.EnumerateFileSystemEntries(destination).Any())
            throw new IOException($"The unpack directory is not empty: {destination}");
        Directory.CreateDirectory(destination);

        using var file = new FileStream(bundlePath, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20);
        using var xz = new XzDecoderStream(file, leaveOpen: true);
        try
        {
            TarFile.ExtractToDirectory(new KeepOpenStream(xz), destination, overwriteFiles: false);
            // The tar end marker can come before the end of the xz stream; reading on runs the block checks and the
            // index comparison.
            xz.CopyTo(Stream.Null);
        }
        catch (Exception ex) when (ex is InvalidDataException or EndOfStreamException or FormatException)
        {
            throw new InvalidDataException(
                $"The setup payload {bundlePath} is damaged or incomplete ({ex.Message}). Download the setup again.", ex);
        }
    }

    /// <summary>Hands a stream to an API that disposes it, without closing it, so it can still be read to its end.</summary>
    private sealed class KeepOpenStream(Stream inner) : Stream
    {
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override int Read(byte[] buffer, int offset, int count) => inner.Read(buffer, offset, count);
        public override int Read(Span<byte> buffer) => inner.Read(buffer);
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
