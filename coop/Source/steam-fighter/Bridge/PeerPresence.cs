/// <summary>
/// Tracks whether the other player's bridge is reachable and publishes it for the in-game HUD.
/// presence.txt holds "&lt;event number&gt; &lt;online|offline&gt; &lt;joined|lost|left|back|-&gt;".
/// </summary>
internal sealed class PeerPresence(string path, Func<string, string, bool, bool> write)
{
    private static readonly TimeSpan LostAfter = TimeSpan.FromSeconds(6);
    private DateTime lastHeard = DateTime.MinValue;
    private bool online;
    private bool everOnline;
    private bool leftOnPurpose;
    private long events;
    private string? pending = "0 offline -";

    internal bool Online => online;
    internal string? LastPublished { get; private set; }

    internal void Heard(DateTime now)
    {
        lastHeard = now;
        if (online) return;
        online = true;
        Publish(everOnline ? "back" : "joined");
        everOnline = true;
        leftOnPurpose = false;
    }

    internal void Left(DateTime now)
    {
        if (!online && leftOnPurpose) return;
        online = false;
        leftOnPurpose = true;
        Publish("left");
    }

    internal void Tick(DateTime now)
    {
        if (online && now - lastHeard > LostAfter)
        {
            online = false;
            Publish("lost");
        }
        if (pending is not null && write(path, pending, true))
        {
            LastPublished = pending;
            pending = null;
        }
    }

    private void Publish(string kind)
    {
        events++;
        pending = $"{events} {(online ? "online" : "offline")} {kind}";
        Console.WriteLine("Peer " + kind);
    }
}
