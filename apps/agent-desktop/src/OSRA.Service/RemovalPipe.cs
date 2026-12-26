using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using Microsoft.Win32;

namespace OSRA.Service;

/// <summary>
/// #624: tells the removal that this service runs (installer/WayOut). Only the system can connect. A program of the child must
/// not be able to take the pipe's place, because the removal would then believe that OSRA can't run. So the pipe has another
/// name at every start, written where an ordinary account can neither read nor write. And because Windows shows everybody the
/// names of open pipes, there is never a moment without one of ours: the next is open before the last is closed, and Windows
/// lets nobody but the system add one under that name.
/// </summary>
internal sealed class RemovalPipe(ILogger<RemovalPipe> log) : BackgroundService
{
    internal const string PipeKey = @"SOFTWARE\OSRA\Removal";
    internal const string PipeValue = "Pipe";
    internal const string Answer = "OSRA 1";
    private static readonly TimeSpan LongestCall = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan AfterTrouble = TimeSpan.FromSeconds(5);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await Task.Yield();
        while (!stoppingToken.IsCancellationRequested)
        {
            NamedPipeServerStream? pipe = null;
            try
            {
                // After trouble there may have been a moment without a pipe, so it also gets a new name then.
                var name = $"OSRA.Removal.{Guid.NewGuid():N}";
                pipe = Open(name, first: true);
                Write(name);
                while (true)
                {
                    await pipe.WaitForConnectionAsync(stoppingToken);
                    var next = Open(name, first: false);
                    try
                    {
                        using var limit = CancellationTokenSource.CreateLinkedTokenSource(stoppingToken);
                        limit.CancelAfter(LongestCall);
                        await AnswerAsync(pipe, limit.Token);
                    }
                    catch (Exception ex) when (ex is IOException or OperationCanceledException && !stoppingToken.IsCancellationRequested)
                    {
                        // The other side hung up early or stayed on the line for too long.
                    }
                    finally
                    {
                        await pipe.DisposeAsync();
                        pipe = next;
                    }
                }
            }
            catch (OperationCanceledException)
            {
                // The service stops.
            }
            catch (Exception ex)
            {
                log.LogWarning("The removal's question could not be answered: {Error}", ex.Message);
                try { await Task.Delay(AfterTrouble, stoppingToken); } catch (OperationCanceledException) { }
            }
            finally
            {
                if (pipe is not null) await pipe.DisposeAsync();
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

    /// <summary>The key belongs to the system and the administrators alone, and is made anew, so older rights don't count.</summary>
    private static void Write(string name)
    {
        var security = new RegistrySecurity();
        security.SetSecurityDescriptorSddlForm(OnlyAdministrators);
        Registry.LocalMachine.DeleteSubKey(PipeKey, throwOnMissingSubKey: false);
        using var key = Registry.LocalMachine.CreateSubKey(PipeKey, RegistryKeyPermissionCheck.ReadWriteSubTree, security);
        key.SetValue(PipeValue, name);
    }

    /// <summary>Not inherited; the system and the administrators, everything.</summary>
    internal const string OnlyAdministrators = "D:P(A;CI;KA;;;SY)(A;CI;KA;;;BA)";

    /// <summary>With <paramref name="first"/> it throws when anybody has a pipe with this name already.</summary>
    internal static NamedPipeServerStream Open(string name, bool first, SecurityIdentifier? account = null)
    {
        var security = new PipeSecurity();
        security.AddAccessRule(new PipeAccessRule(account ?? new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), PipeAccessRights.FullControl, AccessControlType.Allow));
        return NamedPipeServerStreamAcl.Create(name, PipeDirection.InOut, 2, PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous | (first ? PipeOptions.FirstPipeInstance : PipeOptions.None), 0, 0, security);
    }
}
