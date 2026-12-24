using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.Reflection;
using System.Text.Json;
using System.Windows.Forms;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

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
            var actions = new TrayUserActions(new AgentConfig(), store, NullLogger<TrayUserActions>.Instance);
            var sink = new RecordingSink();
            var feedback = new List<SosFeedback?>();
            using var hotkey = new SosHotkey(NullLogger<SosHotkey>.Instance, sink, actions, feedback.Add);

            hotkey.OnHotkeyPressed();
            Assert.Single(feedback);
            Assert.Null(feedback[0]);
            await WaitUntil(() => sink.Messages.Count == 1);
            Assert.Equal(TrayMessageKind.sos, Assert.Single(sink.Messages).Kind);

            await actions.HandleAsync(new TrayMessage(TrayMessageKind.sos_result,
                JsonSerializer.SerializeToElement(new { accepted = false, outcome = "queued", offline = true })));
            await actions.HandleAsync(new TrayMessage(TrayMessageKind.sos_result,
                JsonSerializer.SerializeToElement(new { accepted = true, outcome = "sent" })));
            await actions.HandleAsync(new TrayMessage(TrayMessageKind.sos_result,
                JsonSerializer.SerializeToElement(new { accepted = false, outcome = "refused" })));
            await actions.HandleAsync(new TrayMessage(TrayMessageKind.sos_result,
                JsonSerializer.SerializeToElement(new { accepted = false, outcome = "expired", offline = true })));

            Assert.Equal(new SosFeedback(SosOutcome.queued, Offline: true), feedback[1]);
            Assert.Equal(new SosFeedback(SosOutcome.sent), feedback[2]);
            Assert.Equal(new SosFeedback(SosOutcome.refused), feedback[3]);
            Assert.Equal(new SosFeedback(SosOutcome.expired, Offline: true), feedback[4]);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void FeedbackTitlesUseTheWordsAgreedForTheComputerAndNeverPromiseDeliveryWhileSending()
    {
        var en = new CultureInfo("en");
        Assert.Equal("Sending SOS to your parent…", SosHotkey.FeedbackTitle(null, en));
        Assert.DoesNotContain("Alert sent", SosHotkey.FeedbackTitle(null, en));
        Assert.Equal("Alert sent", SosHotkey.FeedbackTitle(new SosFeedback(SosOutcome.sent), en));
        Assert.Equal("Not sent yet", SosHotkey.FeedbackTitle(new SosFeedback(SosOutcome.queued, Offline: true), en));
        Assert.Equal("Not sent yet", SosHotkey.FeedbackTitle(new SosFeedback(SosOutcome.queued, Offline: false), en));
        Assert.Equal("Alert not sent", SosHotkey.FeedbackTitle(new SosFeedback(SosOutcome.refused), en));
        Assert.Equal("Alert not sent", SosHotkey.FeedbackTitle(new SosFeedback(SosOutcome.expired), en));
        Assert.Equal(string.Empty, SosHotkey.FeedbackBody(null, en));
    }

    [Fact]
    public void FeedbackBodiesUseTheAgreedComputerWordsAndPendingLanguagesKeepTheShortTitle()
    {
        var en = new CultureInfo("en");
        Assert.Equal("OSRA received the alert. If you are in danger, go to a safe place.",
            SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.sent), en));
        Assert.Equal("This computer can't reach OSRA right now and keeps trying. If you are in danger, go to a safe place and ask an adult for help, or call the emergency number.",
            SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.queued, Offline: true), en));
        Assert.Equal("This computer can't reach OSRA right now and keeps trying. If you are in danger, go to a safe place and ask an adult for help, or call the emergency number.",
            SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.queued, Offline: false), en));
        Assert.Equal("Your parents may not know that you need help. If you are in danger, go to a safe place and ask an adult for help, or call the emergency number.",
            SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.refused), en));
        Assert.Equal("This computer had no internet for too long. If you still need help, press SOS again or call the emergency number.",
            SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.expired), en));
        // "Keep your phone with you." is left out on a computer; the phone wording is gone.
        Assert.DoesNotContain("phone", SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.sent), en), StringComparison.OrdinalIgnoreCase);

        // French, Turkish and Urdu bodies are supplied (Neon, 8028058005); Arabic, Indonesian and Malay keep the short title only.
        foreach (var lang in new[] { "fr", "tr", "ur" })
        {
            var culture = new CultureInfo(lang);
            Assert.False(string.IsNullOrWhiteSpace(SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.sent), culture)), $"{lang} sent body");
            Assert.False(string.IsNullOrWhiteSpace(SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.expired), culture)), $"{lang} expired body");
        }
        foreach (var lang in new[] { "ar", "id", "ms" })
        {
            var culture = new CultureInfo(lang);
            Assert.Equal(string.Empty, SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.sent), culture));
            Assert.Equal(string.Empty, SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.queued), culture));
            Assert.Equal(string.Empty, SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.refused), culture));
            Assert.Equal(string.Empty, SosHotkey.FeedbackBody(new SosFeedback(SosOutcome.expired), culture));
        }
    }

    [Fact]
    public void OkButtonUsesWhiteTextOnTheDarkCardWithEnoughContrastAndKeepsAVisibleFocusFrame()
    {
        // #2032 UI/UX Bureau (8030141065): the OK button's text was black on dark blue in the pictures.
        var look = OnSta(() =>
        {
            var type = typeof(SosHotkey).GetNestedType("SosToastForm", BindingFlags.NonPublic)
                ?? throw new InvalidOperationException("SosToastForm not found.");
            using var form = (Form)Activator.CreateInstance(type,
                BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic, binder: null,
                args: new object?[] { new SosFeedback(SosOutcome.sent) }, culture: null)!;
            var button = form.Controls.OfType<Button>().Single();
            var defaultBorder = button.FlatAppearance.BorderSize;
            button.GetType().GetMethod("OnGotFocus", BindingFlags.Instance | BindingFlags.NonPublic)!
                .Invoke(button, [EventArgs.Empty]);
            var focusedBorder = button.FlatAppearance.BorderSize;
            button.GetType().GetMethod("OnLostFocus", BindingFlags.Instance | BindingFlags.NonPublic)!
                .Invoke(button, [EventArgs.Empty]);
            var lostBorder = button.FlatAppearance.BorderSize;
            return (button.ForeColor, button.BackColor, button.FlatStyle, button.FlatAppearance.BorderColor,
                defaultBorder, focusedBorder, lostBorder);
        });

        Assert.Equal(SosHotkey.ToastButtonTextColor, look.ForeColor);
        Assert.Equal(Color.White, look.ForeColor);
        Assert.Equal(SosHotkey.ToastButtonColor, look.BackColor);
        var contrast = Contrast(look.ForeColor, look.BackColor);
        Assert.True(contrast >= 4.5, $"OK button text contrast is {contrast:F2} : 1 (needs at least 4.5 : 1)");
        Assert.Equal(FlatStyle.Flat, look.FlatStyle);
        Assert.Equal(SosHotkey.ToastButtonBorderColor, look.BorderColor);
        Assert.True(Contrast(look.BorderColor, look.BackColor) >= 3.0, "the button frame is visible on the card");
        Assert.Equal(1, look.defaultBorder);
        Assert.Equal(2, look.focusedBorder); // the frame is thicker while the button has the keyboard focus
        Assert.Equal(1, look.lostBorder);
    }

    [Fact]
    public async Task SosMessageCarriesThePressOnBothClocksAndTheFixCapturedAtTheTap()
    {
        var fix = new SosFix(25.2769, 55.2962, 12.5, DateTimeOffset.UtcNow.AddSeconds(-30));
        var sink = new RecordingSink();
        using var hotkey = new SosHotkey(NullLogger<SosHotkey>.Instance, sink, feedback: _ => { },
            location: new FakeLocationSource { LastKnown = fix });

        hotkey.OnHotkeyPressed();
        await WaitUntil(() => sink.Messages.Count >= 1);

        var payload = sink.Messages[0].Payload!.Value;
        Assert.Equal(TrayMessageKind.sos, sink.Messages[0].Kind);
        Assert.True(payload.GetProperty("tappedAtMs").GetInt64() > 0);
        Assert.True(payload.GetProperty("tapTickMs").GetInt64() >= 0);
        var location = payload.GetProperty("location");
        Assert.Equal(fix.Lat, location.GetProperty("lat").GetDouble(), 10);
        Assert.Equal(fix.Lng, location.GetProperty("lng").GetDouble(), 10);
        Assert.Equal(fix.AccuracyM!.Value, location.GetProperty("accuracyM").GetDouble(), 6);
    }

    [Fact]
    public async Task AWindowsLocationCallThatHangsNeverDelaysTheSos()
    {
        var sink = new RecordingSink();
        using var hotkey = new SosHotkey(NullLogger<SosHotkey>.Instance, sink, feedback: _ => { },
            location: new FakeLocationSource { HangLastKnown = true });

        var stopwatch = Stopwatch.StartNew();
        hotkey.OnHotkeyPressed();
        await WaitUntil(() => sink.Messages.Count >= 1, TimeSpan.FromSeconds(4));
        stopwatch.Stop();

        Assert.Equal(TrayMessageKind.sos, sink.Messages[0].Kind);
        Assert.True(stopwatch.ElapsedMilliseconds >= 1_350, $"sent before the 1.5 s bound ({stopwatch.ElapsedMilliseconds} ms)");
        Assert.True(stopwatch.ElapsedMilliseconds < 1_900, $"the SOS waited for a hanging location call ({stopwatch.ElapsedMilliseconds} ms)");
        var location = sink.Messages[0].Payload!.Value.GetProperty("location");
        Assert.Equal(JsonValueKind.Null, location.ValueKind);
    }

    [Fact]
    public async Task AFreshFixWithinTenSecondsFollowsAsALocationMessage()
    {
        var fresh = new SosFix(25.28, 55.30, 8.0, DateTimeOffset.UtcNow);
        var sink = new RecordingSink();
        using var hotkey = new SosHotkey(NullLogger<SosHotkey>.Instance, sink, feedback: _ => { },
            location: new FakeLocationSource { LastKnown = null, Fresh = fresh, FreshDelay = TimeSpan.FromMilliseconds(50) });

        hotkey.OnHotkeyPressed();
        await WaitUntil(() => sink.Messages.Count >= 2, TimeSpan.FromSeconds(3));

        Assert.Equal(TrayMessageKind.sos, sink.Messages[0].Kind);
        Assert.Equal(TrayMessageKind.sos_location, sink.Messages[1].Kind);
        var payload = sink.Messages[1].Payload!.Value;
        Assert.Equal(fresh.Lat, payload.GetProperty("lat").GetDouble(), 10);
        Assert.Equal(fresh.Lng, payload.GetProperty("lng").GetDouble(), 10);
        Assert.Equal(fresh.TakenAt, payload.GetProperty("takenAt").GetDateTimeOffset());
    }

    [Fact]
    public async Task NoFreshFixMeansNoFollowUpMessage()
    {
        var sink = new RecordingSink();
        using var hotkey = new SosHotkey(NullLogger<SosHotkey>.Instance, sink, feedback: _ => { },
            location: new FakeLocationSource { LastKnown = null, Fresh = null });

        hotkey.OnHotkeyPressed();
        await WaitUntil(() => sink.Messages.Count >= 1);
        await Task.Delay(250);
        Assert.Equal(TrayMessageKind.sos, Assert.Single(sink.Messages).Kind);
    }

    private static T OnSta<T>(Func<T> action)
    {
        T result = default!;
        Exception? error = null;
        var thread = new Thread(() =>
        {
            try { result = action(); }
            catch (Exception ex) { error = ex; }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        if (error is not null) throw new AggregateException(error);
        return result;
    }

    /// <summary>WCAG relative-luminance contrast ratio of two colours.</summary>
    private static double Contrast(Color first, Color second)
    {
        static double Luminance(Color c)
        {
            static double Channel(int value)
            {
                var s = value / 255.0;
                return s <= 0.03928 ? s / 12.92 : Math.Pow((s + 0.055) / 1.055, 2.4);
            }
            return 0.2126 * Channel(c.R) + 0.7152 * Channel(c.G) + 0.0722 * Channel(c.B);
        }
        var a = Luminance(first);
        var b = Luminance(second);
        return (Math.Max(a, b) + 0.05) / (Math.Min(a, b) + 0.05);
    }

    private static async Task WaitUntil(Func<bool> condition, TimeSpan? timeout = null)
    {
        var deadline = DateTime.UtcNow + (timeout ?? TimeSpan.FromSeconds(3));
        while (!condition())
        {
            if (DateTime.UtcNow > deadline) throw new Xunit.Sdk.XunitException("Timed out waiting for the SOS message.");
            await Task.Delay(15);
        }
    }

    private sealed class RecordingSink : ITrayCommandSink
    {
        public List<TrayMessage> Messages { get; } = [];
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default)
        {
            lock (Messages) Messages.Add(message);
            return Task.CompletedTask;
        }
    }

    private sealed class FakeLocationSource : ITrayLocationSource
    {
        public bool IsAvailable => true;
        public SosFix? LastKnown { get; init; }
        public bool HangLastKnown { get; init; }
        public SosFix? Fresh { get; init; }
        public TimeSpan FreshDelay { get; init; } = TimeSpan.Zero;

        public Task<bool> CheckAvailableAsync(TimeSpan maxWait, CancellationToken ct = default) => Task.FromResult(true);

        public Task<SosFix?> TryGetLastKnownAsync(TimeSpan maxWait, CancellationToken ct = default) =>
            HangLastKnown ? new TaskCompletionSource<SosFix?>().Task : Task.FromResult(LastKnown);

        public async Task<SosFix?> TryGetFreshAsync(TimeSpan maxWait, CancellationToken ct = default)
        {
            if (FreshDelay > TimeSpan.Zero) await Task.Delay(FreshDelay, ct);
            return Fresh;
        }
    }
}
