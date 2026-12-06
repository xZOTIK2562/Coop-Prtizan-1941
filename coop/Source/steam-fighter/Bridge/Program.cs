using System.Runtime.InteropServices;
using System.Diagnostics;
using System.Text;

return Bridge.Run(args);

internal static class Bridge
{
    private const int Channel = 11744;

    internal static int Run(string[] args)
    {
        try
        {
            if (args is not [var role, var library, ..] || role is not ("probe" or "host" or "client"))
                throw new ArgumentException("Expected role and Steam DLL path.");
            if (role != "probe" && (args.Length != 4 || !ulong.TryParse(args[2], out _)))
                throw new ArgumentException("Expected a peer SteamID64 and mailbox folder.");
            NativeLibrary.SetDllImportResolver(typeof(Bridge).Assembly, (_, _, _) => NativeLibrary.Load(Path.GetFullPath(library)));
            Environment.SetEnvironmentVariable("SteamAppId", "1227530");
            Environment.SetEnvironmentVariable("SteamGameId", "1227530");
            if (!Steam.Init()) throw new InvalidOperationException("SteamAPI_Init failed. Open Steam and verify access to the game.");
            try
            {
                var client = Steam.GetClient();
                if (client == IntPtr.Zero) throw new InvalidOperationException("Steam client interface unavailable.");
                var user = Steam.GetUserInterface(client, Steam.GetUser(), Steam.GetPipe(), "SteamUser020");
                var network = Steam.GetNetworking(client, Steam.GetUser(), Steam.GetPipe(), "SteamNetworking005");
                if (user == IntPtr.Zero || network == IntPtr.Zero)
                    throw new InvalidOperationException("SteamUser020 or SteamNetworking005 unavailable.");
                var self = Steam.GetId(user);
                if (self == 0) throw new InvalidOperationException("No signed-in Steam account.");
                Console.WriteLine("Steam App 1227530 and SteamNetworking005 initialized.");
                if (role == "probe") return 0;
                var peer = ulong.Parse(args[2]);
                if (peer == self) throw new ArgumentException("Use the other player's SteamID64.");
                Directory.CreateDirectory(args[3]);
                RunLoop(role == "host", network, peer, args[3]);
            }
            finally { Steam.Shutdown(); }
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error.Message);
            return 1;
        }
    }

    private static void RunLoop(bool host, IntPtr network, ulong peer, string mailbox)
    {
        var buffer = new byte[1200];
        // Both sides stream their world now: the host its whole mission, player 2 its own squad (and kills).
        var worldOut = new WorldStream();
        var worldIn = new WorldStream();
        var worldPath = Path.Combine(mailbox, "world.txt");
        var peerWorld = Path.Combine(mailbox, "peer-world.txt");
        var worldAt = DateTime.MinValue;
        var worldForceAt = DateTime.MinValue;
        var outgoing = Path.Combine(mailbox, "outgoing.txt");
        var incoming = Path.Combine(mailbox, "incoming.txt");
        var statePath = Path.Combine(mailbox, "state.txt");
        var receiptPath = Path.Combine(mailbox, "receipt.txt");
        var peerState = Path.Combine(mailbox, "peer-state.txt");
        var lastHeartbeat = DateTime.MinValue;
        string? lastState = null;
        var link = new ControlLink(host, packet => Send(network, peer, packet),
            command => WriteMailbox(incoming, command, overwrite: false), message =>
            {
                if (message.StartsWith("Host state ", StringComparison.Ordinal))
                {
                    if (message != lastState && WriteMailbox(peerState, message, overwrite: true))
                        lastState = message;
                }
                else Console.WriteLine(message);
            });
        var sawGame = false;
        var presence = new PeerPresence(Path.Combine(mailbox, "presence.txt"), WriteMailbox);
        var checkGameAt = DateTime.MinValue;
        var gameDeadline = DateTime.UtcNow.AddMinutes(2);
        using var stopped = new CancellationTokenSource();
        Console.CancelKeyPress += (_, e) => { e.Cancel = true; stopped.Cancel(); };
        Console.WriteLine("Waiting for the configured peer. Ctrl+C stops the bridge.");
        var failures = 0;
        while (!stopped.IsCancellationRequested)
        {
          try
          {
            Steam.RunCallbacks();
            var now = DateTime.UtcNow;
            if (now >= checkGameAt)
            {
                var games = Process.GetProcessesByName("Partisans-Win64-Shipping");
                var gameRunning = games.Length > 0;
                foreach (var game in games) game.Dispose();
                if (!gameRunning && (sawGame || now >= gameDeadline))
                {
                    // Tell the other player that we left on purpose, so they see "left" rather than "connection lost".
                    for (var i = 0; i < 3; i++) Send(network, peer, "P1941/3 BYE");
                    return;
                }
                sawGame |= gameRunning;
                checkGameAt = now.AddSeconds(2);
            }
            if (now - lastHeartbeat >= TimeSpan.FromSeconds(2))
            {
                Send(network, peer, "P1941/3 HELLO");
                lastHeartbeat = now;
            }

            if (host && TryTake(receiptPath, out var receipt)) link.Complete(receipt);
            if (!host && link.IsReady(now) && !link.IsWaiting && TryTake(outgoing, out var command))
                link.Queue(command, now);
            link.Tick(now, host ? ReadMailbox(statePath) : null);
            if (now >= worldAt)
            {
                // Resend an unchanged snapshot every 2 s so a player who joined late or lost chunks catches up.
                var force = now >= worldForceAt;
                foreach (var chunk in worldOut.Split(ReadLarge(worldPath), force)) Send(network, peer, chunk);
                if (force) worldForceAt = now.AddSeconds(2);
                worldAt = now.AddMilliseconds(250);
            }

            for (var i = 0; i < 16 && Steam.HasPacket(network, out _, Channel); i++)
            {
                if (!Steam.ReadPacket(network, buffer, (uint)buffer.Length, out var size, out var sender, Channel))
                    break;
                if (sender != peer) continue;
                var packet = Encoding.ASCII.GetString(buffer, 0, (int)size);
                if (WorldStream.IsWorldPacket(packet))
                {
                    presence.Heard(now);
                    if (worldIn.Receive(packet) is { } snapshot) WriteMailbox(peerWorld, snapshot, overwrite: true);
                    continue;
                }
                if (size > 255) continue;
                if (packet == "P1941/3 BYE") { presence.Left(now); continue; }
                presence.Heard(now);
                link.Receive(packet, now);
            }
            presence.Tick(now);
            failures = 0;
          }
          catch (Exception error) when (error is not OutOfMemoryException)
          {
            // A mailbox file held by the game, an antivirus or OneDrive must not stop the bridge: that cut the
            // host off from player 2 for the rest of the mission (1.5.4 test). Log it and go on.
            failures++;
            if (failures <= 20 || failures % 200 == 0)
                Console.Error.WriteLine($"{DateTime.Now:HH:mm:ss} Bridge loop error #{failures}: {error.GetType().Name}: {error.Message}");
          }
          Thread.Sleep(45);
        }
    }

    private static void Send(IntPtr network, ulong peer, string message)
    {
        var bytes = Encoding.ASCII.GetBytes(message);
        var reliable = message.StartsWith("P1941/3 C ", StringComparison.Ordinal)
            || message.StartsWith("P1941/3 A ", StringComparison.Ordinal);
        Steam.SendPacket(network, peer, bytes, (uint)bytes.Length, reliable ? 2 : 0, Channel);
    }

    private static string? ReadMailbox(string path)
    {
        try { return new FileInfo(path).Length <= 255 ? File.ReadAllText(path).Trim() : null; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    private static string? ReadLarge(string path)
    {
        try
        {
            var info = new FileInfo(path);
            return info.Exists && info.Length <= WorldStream.MaxSnapshot ? File.ReadAllText(path) : null;
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    private static bool WriteMailbox(string path, string value, bool overwrite)
    {
        try
        {
            File.WriteAllText(path + ".tmp", value, Encoding.ASCII);
            File.Move(path + ".tmp", path, overwrite);
            return true;
        }
        catch (IOException) { return false; }
        // The game reads the target at that moment (its C runtime does not share delete access): try next time.
        catch (UnauthorizedAccessException) { return false; }
    }

    private static bool TryTake(string path, out string value)
    {
        value = "";
        var claimed = path + ".reading";
        try { File.Move(path, claimed, overwrite: true); }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
        try
        {
            if (new FileInfo(claimed).Length > 255) return false;
            value = File.ReadAllText(claimed).Trim();
            return true;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
        finally
        {
            try { File.Delete(claimed); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}

internal static class Steam
{
    private const string Dll = "steam_api64.dll";

    [DllImport(Dll, EntryPoint = "SteamAPI_Init", CallingConvention = CallingConvention.Cdecl)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool Init();
    [DllImport(Dll, EntryPoint = "SteamAPI_Shutdown", CallingConvention = CallingConvention.Cdecl)]
    internal static extern void Shutdown();
    [DllImport(Dll, EntryPoint = "SteamAPI_RunCallbacks", CallingConvention = CallingConvention.Cdecl)]
    internal static extern void RunCallbacks();
    [DllImport(Dll, EntryPoint = "SteamClient", CallingConvention = CallingConvention.Cdecl)]
    internal static extern IntPtr GetClient();
    [DllImport(Dll, EntryPoint = "SteamAPI_GetHSteamUser", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int GetUser();
    [DllImport(Dll, EntryPoint = "SteamAPI_GetHSteamPipe", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int GetPipe();
    [DllImport(Dll, EntryPoint = "SteamAPI_ISteamClient_GetISteamUser", CallingConvention = CallingConvention.Cdecl)]
    internal static extern IntPtr GetUserInterface(IntPtr client, int user, int pipe, string version);
    [DllImport(Dll, EntryPoint = "SteamAPI_ISteamClient_GetISteamNetworking", CallingConvention = CallingConvention.Cdecl)]
    internal static extern IntPtr GetNetworking(IntPtr client, int user, int pipe, string version);
    [DllImport(Dll, EntryPoint = "SteamAPI_ISteamUser_GetSteamID", CallingConvention = CallingConvention.Cdecl)]
    internal static extern ulong GetId(IntPtr user);
    [DllImport(Dll, EntryPoint = "SteamAPI_ISteamNetworking_SendP2PPacket", CallingConvention = CallingConvention.Cdecl)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool SendPacket(IntPtr network, ulong peer, byte[] bytes, uint size, int sendType, int channel);
    [DllImport(Dll, EntryPoint = "SteamAPI_ISteamNetworking_IsP2PPacketAvailable", CallingConvention = CallingConvention.Cdecl)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool HasPacket(IntPtr network, out uint size, int channel);
    [DllImport(Dll, EntryPoint = "SteamAPI_ISteamNetworking_ReadP2PPacket", CallingConvention = CallingConvention.Cdecl)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool ReadPacket(IntPtr network, [Out] byte[] bytes, uint capacity, out uint size, out ulong sender, int channel);
}
