using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using Microsoft.Win32;

namespace OSRA.Service;

/// <summary>
/// #624: tells the removal that this service runs (installer/WayOut). Only the system can connect. The pipe has another name at
/// every start, written where only an administrator can write, so no program of the child can be there first and make the
/// removal believe that OSRA can't run.
/// </summary>
internal sealed class RemovalPipe(ILogger<RemovalPipe> log) : BackgroundService
{
    internal const string PipeValue = "RemovalPipe";
    internal const string Answer = "OSRA 1";
    private const string OurKey = @"SOFTWARE\OSRA";
    private static readonly TimeSpan LongestCall = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan AfterTrouble = TimeSpan.FromSeconds(5);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await Task.Yield();
        var name = $"OSRA.Removal.{Guid.NewGuid():N}";
        var written = false;
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                await using var pipe = Open(name);
                if (!written)
                {
                    using var key = Registry.LocalMachine.CreateSubKey(OurKey);
                    key.SetValue(PipeValue, name);
                    written = true;
                }
                await pipe.WaitForConnectionAsync(stoppingToken);
                using var limit = CancellationTokenSource.CreateLinkedTokenSource(stoppingToken);
                limit.CancelAfter(LongestCall);
                await AnswerAsync(pipe, limit.Token);
            }
            catch (OperationCanceledException)
            {
                // The service stops, or the other side stayed on the line for too long.
            }
            catch (Exception ex)
            {
                log.LogWarning("The removal's question could not be answered: {Error}", ex.Message);
                try { await Task.Delay(AfterTrouble, stoppingToken); } catch (OperationCanceledException) { }
            }
        }
    }

    /// <summary>The end waits until the other side has read it and hung up.</summary>
    internal static async Task AnswerAsync(Stream pipe, CancellationToken cancellationToken)
    {
        await pipe.WriteAsync(Encoding.ASCII.GetBytes(Answer), cancellationToken);
        await pipe.FlushAsync(cancellationToken);
        _ = await pipe.ReadAsync(new byte[1], cancellationToken);
    }

    private static NamedPipeServerStream Open(string name)
    {
        var security = new PipeSecurity();
        security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), PipeAccessRights.FullControl, AccessControlType.Allow));
        return NamedPipeServerStreamAcl.Create(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 0, 0, security);
    }
}
