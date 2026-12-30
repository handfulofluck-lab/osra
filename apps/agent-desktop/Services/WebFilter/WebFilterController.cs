using System.Net;
using Microsoft.Extensions.Logging.Abstractions;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Puts the four parts of the filter in place and takes them away again, in the order that never leaves the computer
/// without DNS: the resolver must answer before any connection points at it, and the firewall rule comes last on the way
/// in and goes first on the way out.
/// </summary>
internal sealed class WebFilterController(
    AdapterDns dns,
    IFirewallBackend firewall,
    BrowserPolicies policies,
    Func<Func<DnsFilterTable>, Func<IReadOnlyList<IPAddress>>, IDnsServer> createServer,
    Action flushCache,
    UpdateStarts starts) : IDisposable
{
    private static readonly TimeSpan ProbeTime = TimeSpan.FromSeconds(2);

    private readonly object _gate = new();
    private volatile DnsFilterTable _table = DnsFilterTable.Open;
    private volatile IDnsServer? _server;
    private bool _portFreed;
    private bool _holdEnded;
    private volatile bool _updating;

    public static WebFilterController ForWindows(ILogger log, Action<DnsDecision, string> observe)
    {
        var registry = new WindowsMachineRegistry();
        var backend = new WindowsAdapterBackend();
        return new WebFilterController(new AdapterDns(registry, backend, log), new WfpFirewall(log),
            new BrowserPolicies(registry, log),
            (table, upstreams) => new DnsResolver(table, upstreams, observe, log), backend.FlushCache, new UpdateStarts(registry));
    }

    public bool Running => _server is not null;

    /// <summary>
    /// Starts the filter, or checks that all of it is still in place and repairs it. True when somebody had changed it
    /// since the last check. Throws when it cannot run; the caller then calls <see cref="Release"/>.
    /// </summary>
    public bool Enforce(DnsFilterTable table)
    {
        lock (_gate)
        {
            var changed = table.Fingerprint != _table.Fingerprint;
            _table = table;
            var starting = _server is null;
            if (starting)
            {
                firewall.ReservePort();
                _portFreed = false;
                var server = createServer(() => _table, () => dns.Upstreams);
                try
                {
                    server.Start();
                    if (!server.Probe(ProbeTime)) throw new InvalidOperationException("The local DNS resolver does not answer");
                }
                catch
                {
                    server.Dispose();
                    throw;
                }
                _server = server;
            }
            var tampered = dns.Apply();
            if (!firewall.IsActive())
            {
                firewall.Apply();
                tampered |= !starting;
            }
            tampered |= policies.Apply(table);
            // Last: from here on this filter answers by itself. In the service that an update is about to stop, the hold stays.
            if (!_updating) EndHold();
            if (starting || changed) flushCache();
            // While the service was not running, a new list can also be the family's own choice.
            return tampered && !starting;
        }
    }

    /// <summary>The service stops but the family keeps the filter: DNS goes back, the browser settings and the port stay.</summary>
    public void Suspend() => Stop(keepPolicies: true);

    /// <summary>Everything goes back to how it was before OSRA. Also cleans up after an earlier run that crashed.</summary>
    public void Release() => Stop(keepPolicies: false);

    /// <summary>The same before OSRA is removed. Nobody looks after that, so this always looks for a second.</summary>
    public void ReleaseForGood() => Stop(keepPolicies: false, forGood: true);

    /// <summary>
    /// Called by the watchdog when the resolver has stopped answering. Without the lock, because the thread that holds it
    /// may be the one that hangs. Windows then uses the next DNS server in each connection's list.
    /// </summary>
    public void OpenNow()
    {
        firewall.Release();
        firewall.EndHold();
    }

    /// <summary>
    /// #624: directly before an update, so that no site is open while there is no service. Throws when it can't be done, and
    /// then there may be no update. The next service ends it, once its own filter answers.
    /// </summary>
    public void HoldForUpdate()
    {
        lock (_gate)
        {
            if (_server is null) return; // no filter for this family now, so there is nothing to keep
            _updating = true;
            try
            {
                starts.Begin();
                _holdEnded = false;
                firewall.Hold();
            }
            catch
            {
                _updating = false;
                throw;
            }
        }
    }

    /// <summary>The update hasn't come, and this service goes on. Its next check ends the hold.</summary>
    public void UpdateIsOver() => _updating = false;

    /// <summary>This service runs without a filter, so nobody else would end the hold.</summary>
    public void EndHold()
    {
        // The count goes last: while the rules may still be there, it must stay.
        lock (_gate) if (!_holdEnded) _holdEnded = firewall.EndHold() && starts.Forget();
    }

    /// <summary>
    /// True when the new version has crashed at its first starts, again and again. The rules of the update are gone then. The
    /// count stays until a filter answers, so that the next start tells the parent too, if this one also ends early.
    /// </summary>
    public bool EndHoldAfterCrashes()
    {
        var many = true; // also when nobody can look: internet first
        try
        {
            many = starts.TooMany;
        }
        finally
        {
            if (many) firewall.EndHold();
        }
        return many;
    }

    public bool Answers() => _server?.Probe(ProbeTime) ?? true;

    private void Stop(bool keepPolicies, bool forGood = false)
    {
        firewall.Release();
        lock (_gate)
        {
            firewall.Release(); // again, for a start that was in progress
            dns.Restore(forGood);
            if (!keepPolicies) policies.Restore();
            var server = _server;
            _server = null;
            server?.Dispose();
            if (!keepPolicies && !_portFreed)
            {
                firewall.FreePort();
                _portFreed = true; // this runs at every check while the plan is paused
            }
            if (!keepPolicies)
            {
                _updating = false;
                EndHold();
            }
            if (server is not null) flushCache();
        }
    }

    public void Dispose() => Stop(keepPolicies: true);
}

/// <summary>For the service without a paired child, and for the uninstaller.</summary>
public static class WebFilterCleanup
{
    /// <summary>
    /// The very first thing that the service does, so that a crash anywhere after it is counted. Never throws. At the third
    /// start after an update without a filter that answered, the computer has its internet back.
    /// </summary>
    public static void CountStart()
    {
        var many = true;
        try
        {
            many = new UpdateStarts(new WindowsMachineRegistry()).Count();
        }
        catch (Exception)
        {
            // A count that can't be kept must not leave the computer without internet.
        }
        if (many) new WfpFirewall(NullLogger.Instance).EndHold();
    }

    /// <summary>Puts every setting back and removes what the older filter left. Never throws.</summary>
    public static void Run(ILogger? log = null)
    {
        log ??= NullLogger.Instance;
        try
        {
            WebFilterController.ForWindows(log, (_, _) => { }).ReleaseForGood();
            var registry = new WindowsMachineRegistry();
            new OldProxyCleanup(registry, log).Run();
            // A setting that could not be put back stays saved for the next try.
            foreach (var path in new[] { AdapterDns.JournalPath, AdapterDns.LastPath, BrowserPolicies.JournalPath, @"HKLM\SOFTWARE\OSRA\WebFilter" })
                registry.DeleteKeyIfEmpty(path);
        }
        catch (Exception ex)
        {
            log.LogError("The web filter clean-up did not finish: {Error}", ex.Message);
        }
    }
}
