using System.Globalization;
using System.Text.RegularExpressions;

internal sealed class ControlLink(bool host, Action<string> send, Func<string, bool> stage, Action<string> report)
{
    private readonly string nonce = Guid.NewGuid().ToString("N");
    private readonly Dictionary<string, (long Number, string Receipt)> seen = new();
    private readonly HashSet<string> retiredHosts = new();
    private string? remoteHost;
    private string? assignment;
    private string? pendingCommand;
    private long nextNumber = 1;
    private long hostRevision;
    private long clientRevision;
    private DateTime retryAt;
    private DateTime stateAt;
    private DateTime stateExpiresAt;
    private (string Client, long Number)? running;

    internal bool IsWaiting => pendingCommand is not null;
    internal bool IsReady(DateTime now) => assignment is not null && now < stateExpiresAt;

    internal bool Queue(string input, DateTime now)
    {
        if (host || IsWaiting || !IsReady(now)) return false;
        if (input.Split(' ') is not [var addressedHost, var target, var command]
            || addressedHost != remoteHost || target != assignment || !IsCommand(command))
        {
            report("Discarded local input for an outdated assignment.");
            return false;
        }
        pendingCommand = $"P1941/3 C {remoteHost} {nonce} {nextNumber} {assignment} {command}";
        retryAt = now;
        return true;
    }

    internal void Tick(DateTime now, string? state)
    {
        if (host && now >= stateAt)
        {
            send($"P1941/3 S {nonce} {++hostRevision} {state ?? "-"}");
            stateAt = now.AddMilliseconds(500);
        }
        if (!host && pendingCommand is not null && now >= retryAt)
        {
            send(pendingCommand);
            retryAt = now.AddMilliseconds(450);
        }
    }

    internal void Receive(string packet, DateTime now)
    {
        var fields = packet.Split(' ');
        if (fields.Length < 4 || fields[0] != "P1941/3" || !IsNonce(fields[2])) return;
        if (!host && fields[1] == "S")
        {
            if (!TryNumber(fields[3], out var revision) || !ValidState(fields) || retiredHosts.Contains(fields[2])) return;
            if (remoteHost is not null && remoteHost != fields[2])
            {
                if (now < stateExpiresAt) return;
                retiredHosts.Add(remoteHost);
                pendingCommand = null;
                nextNumber = 1;
                clientRevision = 0;
                report("Host changed. Outstanding command cancelled.");
            }
            if (revision <= clientRevision) return;
            remoteHost = fields[2];
            clientRevision = revision;
            assignment = fields[4] == "-" ? null : fields[4];
            stateExpiresAt = now.AddSeconds(3);
            report($"Host state {remoteHost} " + string.Join(" ", fields[4..]));
        }
        else if (host && fields is [_, "C", var destination, var client, var serial, var target, var command]
            && destination == nonce && IsNonce(client) && TryNumber(serial, out var number)
            && TryNumber(target, out _) && IsCommand(command))
        {
            if (seen.TryGetValue(client, out var previous) && number <= previous.Number)
            {
                if (number == previous.Number) SendReceipt(client, number, previous.Receipt);
                return;
            }
            if (running is not null || number != previous.Number + 1
                || (!seen.ContainsKey(client) && seen.Count >= 32)) return;
            if (stage($"{client} {number} {target} {command}")) running = (client, number);
        }
        else if (!host && fields is [_, "A", var sender, var recipient, var sequence, var status]
            && sender == remoteHost && recipient == nonce && TryNumber(sequence, out var acknowledged)
            && acknowledged == nextNumber && pendingCommand is not null && IsStatus(status))
        {
            report($"Command {nextNumber}: {status}");
            pendingCommand = null;
            nextNumber++;
        }
    }

    internal void Complete(string receipt)
    {
        if (!host || running is not { } current) return;
        var fields = receipt.Split(' ');
        if (fields is not [var client, var serial, var status] || client != current.Client
            || !TryNumber(serial, out var number) || number != current.Number || !IsStatus(status)) return;
        seen[client] = (number, status);
        running = null;
        SendReceipt(client, number, status);
        report($"Command {number}: {status}");
    }

    private void SendReceipt(string client, long number, string status) =>
        send($"P1941/3 A {nonce} {client} {number} {status}");

    // State: "<assignment generation> <slot>:<x>:<y>:<z> ..." with up to six fighters handed to player 2, or "-".
    internal const int MaxSlots = 6;
    private static readonly Regex Fighter = new(@"^[1-6]:-?\d{1,8}:-?\d{1,8}:-?\d{1,8}$", RegexOptions.CultureInvariant);
    private static bool ValidState(string[] fields) =>
        fields is [_, _, _, _, "-"] ||
        (fields.Length is >= 6 and <= 5 + MaxSlots && TryNumber(fields[4], out _)
         && fields[5..].All(Fighter.IsMatch)
         && fields[5..].Select(f => f[0]).Distinct().Count() == fields.Length - 5);

    private static bool IsNonce(string value) => Guid.TryParseExact(value, "N", out _);
    private static bool TryNumber(string value, out long number) =>
        long.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out number) && number > 0;
    private static bool IsStatus(string value) => value is "submitted" or "unassigned" or "stale" or "error";
    // Commands, each addressed to a set of slots ("*" = every handed-over fighter, or "1,3,4"):
    //   M:<slots>:<x>:<y>:<z>  move to a point     MQ:... add the point to the fighters' queue
    //   N|S|W|E:<slots>        one step            QN|QS|QW|QE:<slots> queued step
    //   X:<slots>              clear the queue / stop
    private const string Slots = @"(\*|[1-6](,[1-6]){0,5})";
    private static readonly Regex Command = new(
        $@"^(MQ?:{Slots}:-?\d{{1,8}}:-?\d{{1,8}}:-?\d{{1,8}}|Q?[NSWE]:{Slots}|X:{Slots})$", RegexOptions.CultureInvariant);
    internal static bool IsCommand(string value) => value.Length <= 64 && Command.IsMatch(value);
}
