Grammar();
Presence();
World();
Run("normal", 0, false);
Run("latency and dropped/reordered packets", 250, true);

static void Run(string mode, int delay, bool impair)
{
    var network = new List<(DateTime At, bool ToHost, string Packet)>();
    var reports = new List<string>();
    var applied = new List<string>();
    var staged = new Queue<(DateTime At, string Mail)>();
    var now = new DateTime(2026, 12, 4, 20, 0, 0, DateTimeKind.Utc);
    var target = "1";
    var snapshot = "1 1:10:20:30 2:40:50:60";
    var droppedCommand = false;
    var droppedReceipt = false;
    var withheldStage = impair;
    string HostNonce() => reports.Last(r => r.StartsWith("Host state ")).Split(' ')[2];

    void Send(bool toHost, string packet)
    {
        if (impair && toHost && !droppedCommand)
        {
            droppedCommand = true;
            return;
        }
        if (impair && !toHost && packet.Contains(" A ") && !droppedReceipt)
        {
            droppedReceipt = true;
            return;
        }
        var latency = packet.Contains(" S ") && impair && packet.Split(' ')[3] == "1" ? 800 : delay;
        network.Add((now.AddMilliseconds(latency), toHost, packet));
        if (impair && toHost) network.Add((now.AddMilliseconds(latency + 80), true, packet));
    }

    var host = new ControlLink(true, p => Send(false, p), mail =>
    {
        if (withheldStage) { withheldStage = false; return false; }
        staged.Enqueue((now.AddMilliseconds(120), mail));
        return true;
    }, _ => { });
    var client = new ControlLink(false, p => Send(true, p), _ => false, reports.Add);

    void Advance(int milliseconds)
    {
        var end = now.AddMilliseconds(milliseconds);
        while (now < end)
        {
            host.Tick(now, snapshot);
            client.Tick(now, null);
            foreach (var delivery in network.Where(m => m.At <= now).ToArray())
            {
                network.Remove(delivery);
                (delivery.ToHost ? host : client).Receive(delivery.Packet, now);
            }
            while (staged.TryPeek(out var job) && job.At <= now)
            {
                staged.Dequeue();
                var f = job.Mail.Split(' ');
                var status = f[2] == target ? "submitted" : "stale";
                if (status == "submitted") applied.Add(f[3]);
                host.Complete($"{f[0]} {f[1]} {status}");
            }
            now = now.AddMilliseconds(20);
        }
    }

    void Check(bool result, string failure)
    {
        if (!result) throw new Exception($"{mode}: {failure}");
    }

    Advance(1100);
    var firstNonce = HostNonce();
    Check(client.Queue($"{firstNonce} 1 E:*", now), "first command not queued");
    Check(!client.Queue($"{firstNonce} 1 W:*", now), "accepted concurrent command");
    Advance(3500);
    Check(applied.SequenceEqual(["E:*"]) && reports.Contains("Command 1: submitted"), "missing or duplicated first action");
    Check(client.Queue($"{firstNonce} 1 MQ:1,2:5000:-300:12", now), "queued movement refused");
    Advance(1800);
    Check(client.Queue($"{firstNonce} 1 X:2", now), "queue clear refused");
    Advance(1800);
    Check(applied.SequenceEqual(["E:*", "MQ:1,2:5000:-300:12", "X:2"]), "commands out of order");
    Check(client.Queue($"{firstNonce} 1 S:1", now), "reassignment scenario did not queue");
    target = "2";
    snapshot = "2 1:40:50:60";
    Advance(1800);
    Check(applied.Count == 3 && reports.Contains("Command 4: stale"), "old command reached a reassigned fighter");
    Check(!client.Queue($"{firstNonce} 1 N:*", now), "buffered input retargeted to newer assignment");
    Check(reports.Any(r => r.EndsWith("2 1:40:50:60")), "authoritative snapshot not received");
    snapshot = "-";
    Advance(900);
    Check(!client.Queue($"{firstNonce} 2 W:*", now), "movement enabled after release");
    target = "3";
    snapshot = "3 1:80:90:100 4:-1:-2:-3";
    reports.Clear();
    client = new ControlLink(false, p => Send(true, p), _ => false, reports.Add);
    Advance(1100);
    Check(reports.Any(r => r.EndsWith("3 1:80:90:100 4:-1:-2:-3")), "restarted client did not receive current state");
    Check(client.Queue($"{firstNonce} 3 M:4:1:2:3", now), "restarted client cannot send");
    Advance(1800);
    Check(applied.SequenceEqual(["E:*", "MQ:1,2:5000:-300:12", "X:2", "M:4:1:2:3"]), "restarted client command missing");
    if (impair) Check(droppedCommand && droppedReceipt, "loss scenario not exercised");
    Console.WriteLine($"PASS {mode}: delivery, order, deduplication, delayed acknowledgement, reassignment, state, release and client restart");
}

static void Grammar()
{
    string[] good = ["M:*:1:2:3", "MQ:1,2,6:-5000:300:-12", "N:1", "QE:*", "X:3,4", "M:1:12345678:-12345678:0"];
    string[] bad = ["N", "X", "M:*:1:2", "M:7:1:2:3", "M:1,,2:1:2:3", "Q:1", "QX:1", "M:*:123456789:0:0", "M:* :1:2:3", "E:1,2,3,4,5,6,1"];
    foreach (var command in good) if (!ControlLink.IsCommand(command)) throw new Exception("rejected " + command);
    foreach (var command in bad) if (ControlLink.IsCommand(command)) throw new Exception("accepted " + command);
    Console.WriteLine("PASS command grammar");
}

static void Presence()
{
    var written = new List<string>();
    var presence = new PeerPresence("p", (_, value, _) => { written.Add(value); return true; });
    var t = new DateTime(2026, 12, 5, 16, 0, 0, DateTimeKind.Utc);
    presence.Tick(t);
    presence.Heard(t.AddSeconds(1)); presence.Tick(t.AddSeconds(1));
    presence.Heard(t.AddSeconds(3)); presence.Tick(t.AddSeconds(5));
    presence.Tick(t.AddSeconds(10));
    presence.Heard(t.AddSeconds(12)); presence.Tick(t.AddSeconds(12));
    presence.Left(t.AddSeconds(13)); presence.Tick(t.AddSeconds(13));
    presence.Left(t.AddSeconds(13.5)); presence.Tick(t.AddSeconds(14));
    string[] expected = ["0 offline -", "1 online joined", "2 offline lost", "3 online back", "4 offline left"];
    if (!written.SequenceEqual(expected)) throw new Exception("presence: " + string.Join(" | ", written));
    Console.WriteLine("PASS presence: joined, lost, back, left");
}

static void World()
{
    var host = new WorldStream();
    var client = new WorldStream();
    var snapshot = string.Join("\n", Enumerable.Range(1, 120).Select(i => $"E BP_Enemy_Soldier_C_{i} {i * 10} {-i * 7} 120 90 1 100"));
    var packets = host.Split(snapshot);
    if (packets.Count < 3 || packets.Any(p => p.Length > 1100)) throw new Exception("world: bad split");
    if (host.Split(snapshot).Count != 0) throw new Exception("world: resent unchanged snapshot");
    string? result = null;
    foreach (var packet in packets.Reverse()) result = client.Receive(packet) ?? result;
    if (result != snapshot) throw new Exception("world: reordered frame not rebuilt");
    // Lost chunk: frame 2 never completes; frame 3 still arrives; a late frame-2 chunk is ignored.
    var second = host.Split(snapshot + "\nX");
    var third = host.Split(snapshot + "\nY");
    foreach (var packet in second.Skip(1)) if (client.Receive(packet) is not null) throw new Exception("world: incomplete frame accepted");
    foreach (var packet in third) result = client.Receive(packet) ?? result;
    if (result != snapshot + "\nY") throw new Exception("world: newer frame lost");
    if (client.Receive(second[0]) is not null) throw new Exception("world: stale frame accepted");
    if (client.Receive("P1941/3 W 9 5 2 x") is not null || client.Receive("P1941/3 W x") is not null) throw new Exception("world: bad packet accepted");
    if (host.Split(snapshot + "\nY", force: true).Count == 0) throw new Exception("world: forced resend missing");
    Console.WriteLine("PASS world stream: chunks, reorder, loss, stale frames, forced resend");
}
