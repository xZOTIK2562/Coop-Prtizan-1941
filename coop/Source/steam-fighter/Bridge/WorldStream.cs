using System.Text;

/// <summary>
/// The host's world snapshot (every character's position, rotation and state) is larger than one Steam packet.
/// It is split into numbered chunks sent unreliably; the client rebuilds a frame only when every chunk of it
/// arrived and it is newer than the last one. A lost chunk only costs one frame: the next follows in ~250 ms.
/// Packet: "P1941/3 W &lt;frame&gt; &lt;index&gt; &lt;count&gt; &lt;payload&gt;".
/// </summary>
internal sealed class WorldStream
{
    internal const int ChunkPayload = 1000;
    internal const int MaxSnapshot = 64 * 1024;
    private const string Prefix = "P1941/3 W ";
    private long frame;
    private string? lastSent;
    private long newestFrame;
    private readonly Dictionary<long, string?[]> pending = new();

    internal static bool IsWorldPacket(string packet) => packet.StartsWith(Prefix, StringComparison.Ordinal);

    /// <summary>Host: packets for a snapshot, or nothing when it did not change or is too large.</summary>
    internal IReadOnlyList<string> Split(string? snapshot, bool force = false)
    {
        if (snapshot is null || snapshot.Length == 0 || snapshot.Length > MaxSnapshot) return [];
        if (!force && snapshot == lastSent) return [];
        lastSent = snapshot;
        frame++;
        var count = (snapshot.Length + ChunkPayload - 1) / ChunkPayload;
        var packets = new List<string>(count);
        for (var i = 0; i < count; i++)
        {
            var part = snapshot.Substring(i * ChunkPayload, Math.Min(ChunkPayload, snapshot.Length - i * ChunkPayload));
            packets.Add($"{Prefix}{frame} {i} {count} {part}");
        }
        return packets;
    }

    /// <summary>Client: returns a complete snapshot once its last missing chunk arrives.</summary>
    internal string? Receive(string packet)
    {
        if (!IsWorldPacket(packet)) return null;
        var rest = packet.AsSpan(Prefix.Length);
        if (!TakeNumber(ref rest, out var number) || !TakeNumber(ref rest, out var index) || !TakeNumber(ref rest, out var count))
            return null;
        if (count is < 1 or > MaxSnapshot / ChunkPayload + 1 || index >= count || number <= newestFrame) return null;
        if (!pending.TryGetValue(number, out var parts))
        {
            parts = new string?[count];
            pending[number] = parts;
            foreach (var old in pending.Keys.Where(k => k < number - 8).ToList()) pending.Remove(old);
        }
        if (parts.Length != count) return null;
        parts[index] = rest.ToString();
        if (parts.Any(p => p is null)) return null;
        newestFrame = number;
        foreach (var old in pending.Keys.Where(k => k <= number).ToList()) pending.Remove(old);
        return string.Concat(parts);
    }

    private static bool TakeNumber(ref ReadOnlySpan<char> text, out long value)
    {
        value = 0;
        var space = text.IndexOf(' ');
        if (space <= 0 || !long.TryParse(text[..space], out value) || value < 0) return false;
        text = text[(space + 1)..];
        return true;
    }

    internal static byte[] Encode(string packet) => Encoding.ASCII.GetBytes(packet);
}
