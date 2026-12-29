using System.Runtime.InteropServices;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

// The lock page takes the same keys, and Windows gives them to one window only.
[Collection("The lock page")]
public sealed class SosHotkeyFeedbackTests
{
    [Fact]
    public async Task ToastFollowsTheServiceResultInsteadOfPromisingDelivery()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-sos-feedback", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var actions = new TrayUserActions(ServiceLinks.Told(pinSet: true), store, NullLogger<TrayUserActions>.Instance);
            var sink = new RecordingSink();
            var feedback = new List<bool?>();
            using var hotkey = new SosHotkey(NullLogger<SosHotkey>.Instance, sink, actions, feedback.Add);

            hotkey.OnHotkeyPressed();
            Assert.Equal([null], feedback);
            Assert.Equal(TrayMessageKind.sos, Assert.Single(sink.Messages).Kind);

            await actions.HandleAsync(new TrayMessage(TrayMessageKind.sos_result,
                JsonSerializer.SerializeToElement(new { accepted = false })));
            await actions.HandleAsync(new TrayMessage(TrayMessageKind.sos_result,
                JsonSerializer.SerializeToElement(new { accepted = true })));

            Assert.Equal([null, false, true], feedback);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void FeedbackCopyDoesNotPromiseDeliveryBeforeTheAcceptedResult()
    {
        Assert.DoesNotContain("sent", SosHotkey.FeedbackText(null), StringComparison.OrdinalIgnoreCase);
        Assert.Equal("Couldn't send the SOS. Trying again.", SosHotkey.FeedbackText(false));
        Assert.Equal("SOS sent to your parent", SosHotkey.FeedbackText(true));
    }

    // Mutant: a message loop that keeps the calls and the messages of its own windows to itself.
    [Fact]
    public async Task TheWordsComeOnTheScreen()
    {
        using var hotkey = new SosHotkey(NullLogger<SosHotkey>.Instance, new RecordingSink());
        await hotkey.StartAsync(CancellationToken.None);
        try
        {
            Assert.Equal(SosHotkey.FeedbackText(null), await WordsOnTheScreen(hotkey));
        }
        finally
        {
            await hotkey.StopAsync(CancellationToken.None);
        }
    }

    // The program starts while the lock page has the keys, for example after a crash or when the computer was locked at sign-in.
    // Mutants: give up after the first refusal, and the keys stay dead after the unlock; end the loop, and no answer is shown.
    [Fact]
    public void TheKeysWorkWhenTheOtherWindowHasGone()
    {
        Exception? failed = null;
        // Windows takes the keys back only from the thread that has them.
        var thread = new Thread(() =>
        {
            const int id = 7;
            using var hotkey = new SosHotkey(NullLogger<SosHotkey>.Instance, new RecordingSink());
            try
            {
                Assert.True(SosHotkey.TakeKeys(IntPtr.Zero, id));
                hotkey.StartAsync(CancellationToken.None).GetAwaiter().GetResult();
                Assert.Equal(SosHotkey.FeedbackText(null), Task.Run(() => WordsOnTheScreen(hotkey)).GetAwaiter().GetResult());
                Assert.True(UnregisterHotKey(IntPtr.Zero, id));
                var watch = System.Diagnostics.Stopwatch.StartNew();
                var taken = false;
                while (!taken && watch.Elapsed < TimeSpan.FromSeconds(20))
                {
                    Thread.Sleep(1500);
                    taken = !SosHotkey.TakeKeys(IntPtr.Zero, id);
                    if (!taken) UnregisterHotKey(IntPtr.Zero, id);
                }
                Assert.True(taken);
            }
            catch (Exception ex)
            {
                failed = ex;
            }
            finally
            {
                UnregisterHotKey(IntPtr.Zero, id);
                hotkey.StopAsync(CancellationToken.None).GetAwaiter().GetResult();
            }
        });
        thread.Start();
        Assert.True(thread.Join(TimeSpan.FromSeconds(60)));
        Assert.True(failed is null, failed?.ToString());
    }

    [DllImport("user32.dll")]
    private static extern bool UnregisterHotKey(IntPtr window, int id);

    // Mutant: leave the error to Windows Forms. It opens its own dialog then, and nothing is in the log.
    [Fact]
    public async Task AnErrorInTheAnswerNeverEndsTheKeysLoop()
    {
        var log = new ErrorLog();
        using var hotkey = new SosHotkey(log, new RecordingSink());
        await hotkey.StartAsync(CancellationToken.None);
        try
        {
            for (var i = 0; i < 100 && log.Errors.IsEmpty; i++)
            {
                if (i % 20 == 0) hotkey.Post(() => throw new InvalidOperationException("the answer broke"));
                await Task.Delay(100);
            }
            Assert.Contains(log.Errors, error => error.Message == "the answer broke");
            Assert.Equal(SosHotkey.FeedbackText(null), await WordsOnTheScreen(hotkey));
        }
        finally
        {
            await hotkey.StopAsync(CancellationToken.None);
        }
    }

    private static async Task<string?> WordsOnTheScreen(SosHotkey hotkey)
    {
        string? seen = null;
        // A window that another test left in the list doesn't count.
        var old = System.Windows.Forms.Application.OpenForms.Cast<System.Windows.Forms.Form>().ToHashSet();
        for (var i = 0; i < 100 && seen is null; i++)
        {
            if (i % 20 == 0) hotkey.OnHotkeyPressed(); // the first may come before the loop is there
            await Task.Delay(100);
            try
            {
                seen = System.Windows.Forms.Application.OpenForms.Cast<System.Windows.Forms.Form>()
                    .Where(form => !old.Contains(form) && form.Visible && form.Text == AgentStrings.SosToastTitle())
                    .Select(form => form.Controls.OfType<System.Windows.Forms.Label>().Single().Text)
                    .FirstOrDefault(words => words.Length > 0); // the window is there a moment before its words
            }
            catch (InvalidOperationException)
            {
                // The list has changed at this moment.
            }
        }
        return seen;
    }

    private sealed class ErrorLog : ILogger<SosHotkey>
    {
        public System.Collections.Concurrent.ConcurrentQueue<Exception> Errors { get; } = new();
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            if (exception is not null) Errors.Enqueue(exception);
        }
    }

    private sealed class RecordingSink : ITrayCommandSink
    {
        public List<TrayMessage> Messages { get; } = [];
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default)
        {
            Messages.Add(message);
            return Task.CompletedTask;
        }
    }
}
