using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: the lock page when the service gives no answer.</summary>
public sealed class LockPageTests
{
    // Mutants: open the page without an answer; hide or switch off the field or the button; empty the field; keep the
    // sentence after a wrong PIN. The workflow sets OSRA_PICTURES and keeps the two pictures for the people who review the words.
    [Theory]
    [InlineData("en")]
    [InlineData("ar")]
    public void WithoutAnAnswerThePageSaysSoAndTakesASecondTry(string language) => OnItsOwnThread(() => Try(language));

    // Mutants: open the page during a wait; say nothing; keep the field full. Pictures as above.
    [Theory]
    [InlineData("en")]
    [InlineData("ar")]
    public void AWaitSaysHowLongItIs(string language) => OnItsOwnThread(() =>
    {
        CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo(language);
        var closed = 0;
        using var page = new LockOverlay.OverlayForm(() => closed++, _ => Task.FromResult(new PinReply(PinAnswer.Wait, 15)), Choose,
            AgentStrings.OverlayLockedTitle(), AgentStrings.OverlayLockedMessage(), Screen.PrimaryScreen!.Bounds, showPinInput: true);
        page.Show();
        try
        {
            var box = Assert.Single(All(page).OfType<TextBox>());
            box.Text = "4821";
            Assert.Single(All(page).OfType<Button>(), button => button.Visible).PerformClick();
            Assert.Equal(0, closed);
            Assert.Equal("", box.Text);
            Assert.Contains(All(page).OfType<Label>(), label => label.Visible && label.Text == AgentStrings.PinWait(15));
            Picture(page, $"lock-page-wait-{language}");
        }
        finally
        {
            page.AllowCloseAndClose();
        }
    });

    // Somebody who hears Narrator presses "Accessibility" to end it. Mutants: hide the buttons then; never hide them.
    [Fact]
    public void TheButtonsForAccessibilityStayWhileOneOfTheProgramsRuns() => OnItsOwnThread(() =>
    {
        LockOverlay.OverlayForm page;
        try
        {
            LockOverlay.Own = new OwnScreen { StartLoop = _ => { }, Toggle = _ => { }, Sos = () => { } };
            page = new LockOverlay.OverlayForm(() => { }, _ => Task.FromResult<PinReply>(PinAnswer.Wrong), Choose,
                "t", "m", Screen.PrimaryScreen!.Bounds, showPinInput: true);
        }
        finally
        {
            LockOverlay.Own = null;
        }
        using (page)
        {
            page.Show();
            try
            {
                page.ShowAids([]);
                var open = Assert.Single(All(page).OfType<Button>(), button => button.Text == AgentStrings.Accessibility());
                Assert.Equal(0, Shown());
                open.PerformClick();
                Assert.Equal(3, Shown());
                open.PerformClick();
                Assert.Equal(0, Shown());

                page.ShowAids([Aid.narrator]);
                open.PerformClick();
                Assert.Equal(3, Shown());
                page.ShowAids([Aid.narrator, Aid.magnifier, Aid.keyboard]);
                open.PerformClick();
                Assert.Equal(3, Shown());
                page.ShowAids([]);
                open.PerformClick();
                Assert.Equal(0, Shown());
            }
            finally
            {
                page.AllowCloseAndClose();
            }
        }

        int Shown() => All(page).OfType<CheckBox>().Count(choice => choice.Visible);
    });

    private static void OnItsOwnThread(Action test)
    {
        Exception? failed = null;
        var thread = new Thread(() =>
        {
            try { test(); }
            catch (Exception ex) { failed = ex; }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        Assert.True(thread.Join(TimeSpan.FromSeconds(60)));
        Assert.True(failed is null, failed?.ToString());
    }

    // Mutants: one reason for all pages; close the page with the first reason that ends; leave the page when the last one ends.
    [Fact]
    public void ThePageStaysUntilItsLastReasonIsOver()
    {
        static Task<PinReply> Check(string _) => Task.FromResult<PinReply>(PinAnswer.Wrong);
        try
        {
            LockOverlay.Show(LockReason.ScreenTime, "time", "m", Check, Choose);
            Assert.All(Open(), title => Assert.Equal("time", title));
            LockOverlay.Show(LockReason.Parent, "parent", "m", Check, Choose);
            Assert.All(Open(), title => Assert.Equal("parent", title));

            LockOverlay.Hide(LockReason.ScreenTime);
            Assert.All(Open(), title => Assert.Equal("parent", title));
            LockOverlay.Show(LockReason.ScreenTime, "time", "m", Check, Choose);
            Assert.All(Open(), title => Assert.Equal("parent", title));

            LockOverlay.Hide(LockReason.Parent);
            Assert.All(Open(), title => Assert.Equal("time", title));
            LockOverlay.Hide(LockReason.ScreenTime);
            Assert.Empty(LockOverlay.OpenTitles());

            LockOverlay.Show(LockReason.Parent, "parent", "m", Check, Choose);
            LockOverlay.Show(LockReason.ScreenTime, "time", "m", Check, Choose);
            LockOverlay.HideAll();
            Assert.Empty(LockOverlay.OpenTitles());
        }
        finally
        {
            LockOverlay.HideAll();
        }

        static string[] Open()
        {
            var titles = LockOverlay.OpenTitles();
            Assert.Equal(Screen.AllScreens.Length, titles.Length);
            return titles;
        }
    }

    // Pause and then Lock; the daily limit and then bedtime. Mutants: look only at the reason; only at the title, which is the
    // same for both of the screen time; empty the field.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void OtherWordsForTheSameReasonAreShown(bool screenTime)
    {
        static Task<PinReply> Check(string _) => Task.FromResult<PinReply>(PinAnswer.Wrong);
        var reason = screenTime ? LockReason.ScreenTime : LockReason.Parent;
        var (first, second) = screenTime
            ? ((AgentStrings.AppName(), AgentStrings.OverlayScreenTimeMessage()), (AgentStrings.AppName(), AgentStrings.OverlayBedtimeMessage()))
            : ((AgentStrings.OverlayPausedTitle(), AgentStrings.OverlayPausedMessage()), (AgentStrings.OverlayLockedTitle(), AgentStrings.OverlayLockedMessage()));
        try
        {
            foreach (var (title, message) in new[] { first, second, first })
            {
                LockOverlay.Show(reason, title, message, Check, Choose);
                Assert.Equal(Screen.AllScreens.Length, LockOverlay.OpenTitles().Length);
                Assert.All(LockOverlay.OpenTitles(), open => Assert.Equal(title, open));
                var other = message == first.Item2 ? second.Item2 : first.Item2;
                Assert.True(LockOverlay.OnPages(pages => pages.All(page =>
                    All(page).Any(part => part.Text == message) && All(page).All(part => part.Text != other))));
                if (LockOverlay.OnPages(pages => pages[0].Typed) == "") LockOverlay.OnPages(pages => pages[0].Typed = "48");
                Assert.Equal("48", LockOverlay.OnPages(pages => pages[0].Typed));
            }
        }
        finally
        {
            LockOverlay.HideAll();
        }
    }

    // Mutant: leave the error to Windows Forms, and its own dialog stands over the page.
    [Fact]
    public void AnErrorOnThePageOpensNoOtherWindow()
    {
        static Task<PinReply> Check(string _) => Task.FromResult<PinReply>(PinAnswer.Wrong);
        try
        {
            LockOverlay.Show(LockReason.Parent, "parent", "m", Check, Choose);
            LockOverlay.Post(() => throw new InvalidOperationException("the page broke"));
            using var later = new ManualResetEventSlim();
            LockOverlay.Post(later.Set);
            Assert.True(later.Wait(TimeSpan.FromSeconds(20)));
            for (var i = 0; i < 20; i++)
            {
                Thread.Sleep(100);
                try
                {
                    Assert.Empty(Application.OpenForms.OfType<ThreadExceptionDialog>());
                }
                catch (InvalidOperationException)
                {
                    // The list has changed at this moment.
                }
            }
            Assert.All(LockOverlay.OpenTitles(), title => Assert.Equal("parent", title));
            Assert.NotEmpty(LockOverlay.OpenTitles());
        }
        finally
        {
            LockOverlay.HideAll();
        }
    }

    // The list of screens is read again while the reason stays the same. Mutants: read it only for a new reason; open a new
    // window for the PIN and lose what is typed; leave the window of a screen that has gone.
    [Fact]
    public void AScreenThatIsConnectedTurnedOrRemovedIsCoveredAndTheTypedPinStays()
    {
        static Task<PinReply> Check(string _) => Task.FromResult<PinReply>(PinAnswer.Wrong);
        var screen = Screen.PrimaryScreen!.Bounds;
        var left = screen with { Width = screen.Width / 2 };
        var right = left with { X = left.Right };
        var turned = new Rectangle(right.X, right.Y, right.Height / 2, right.Width);
        IReadOnlyList<Rectangle> now = [left];
        try
        {
            LockOverlay.Areas = () => now;
            LockOverlay.Show(LockReason.Parent, "parent", "m", Check, Choose);
            Assert.Equal(new[] { left }, Covered());
            LockOverlay.OnPages(pages => pages[0].Typed = "48");

            foreach (var next in new Rectangle[][] { [left, right], [left, turned], [right, left], [left] })
            {
                now = next;
                var watch = System.Diagnostics.Stopwatch.StartNew();
                while (!Covered().SequenceEqual(next))
                {
                    Assert.True(watch.Elapsed < TimeSpan.FromSeconds(5), string.Join(" ", Covered()));
                    Thread.Sleep(50); // questions without a pause leave the page's own clock no time
                }
                Assert.Equal("48", LockOverlay.OnPages(pages => pages[0].Typed));
                Assert.Equal(1, LockOverlay.OnPages(pages => pages.SelectMany(All).OfType<TextBox>().Count()));
            }
            now = []; // for a moment Windows may know no screen at all
            Thread.Sleep(600);
            Assert.Equal(new[] { left }, Covered());
        }
        finally
        {
            LockOverlay.Areas = ScreenFront.Areas;
            LockOverlay.HideAll();
        }

        static Rectangle[] Covered() => LockOverlay.OnPages(pages => pages.Select(page => page.Bounds).ToArray());
    }

    private static Task<bool> Choose(PinOpenChoice _) => Task.FromResult(false);

    private static void Try(string language)
    {
        CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo(language);
        var closed = 0;
        var asked = new List<string>();
        var chosen = new List<PinOpenChoice>();
        var answers = new Queue<PinAnswer>([PinAnswer.NoAnswer, PinAnswer.Wrong, PinAnswer.Right, PinAnswer.Right]);
        using var page = new LockOverlay.OverlayForm(() => closed++, entered =>
        {
            asked.Add(entered);
            return Task.FromResult<PinReply>(answers.Dequeue());
        }, choice =>
        {
            chosen.Add(choice);
            return Task.FromResult(chosen.Count > 1); // the first time it can't be stored
        }, AgentStrings.OverlayLockedTitle(), AgentStrings.OverlayLockedMessage(), Screen.PrimaryScreen!.Bounds, showPinInput: true);
        page.Show();
        try
        {
            var box = Assert.Single(All(page).OfType<TextBox>());
            var button = Assert.Single(All(page).OfType<Button>(), each => each.Visible);
            // Mutant: leave the button in the page's dark blue, with black words on it.
            Assert.True(button.BackColor.GetBrightness() - button.ForeColor.GetBrightness() > 0.5);
            box.Text = "4821";
            button.PerformClick();

            Assert.Equal(0, closed);
            Assert.Contains(All(page).OfType<Label>(), label => label.Visible && label.Text == AgentStrings.ServiceNotAnswering());
            Assert.True(box.Visible && box.Enabled && button.Visible && button.Enabled);
            Assert.Equal("4821", box.Text);
            Picture(page, $"lock-page-no-answer-{language}");

            button.PerformClick();
            Assert.Equal(0, closed);
            Assert.Equal("", box.Text);
            Assert.DoesNotContain(All(page).OfType<Label>(), label => label.Text == AgentStrings.ServiceNotAnswering());
            box.Text = "4821";
            button.PerformClick();

            // osra#2248. Mutants: open with the PIN alone; choose a time beforehand; close although nothing was stored.
            Assert.Equal(0, closed);
            Assert.True(page.IsChoosing);
            Assert.False(box.Visible || button.Visible);
            Assert.Equal("", box.Text);
            var choices = All(page).OfType<Button>().Where(each => each.Visible).ToArray();
            Assert.Equal([AgentStrings.PinOpen15Minutes(), AgentStrings.PinOpen1Hour(), AgentStrings.PinOpenUntilLocked()], choices.Select(each => each.Text));
            Assert.Contains(All(page).OfType<Label>(), label => label.Visible && label.Text == AgentStrings.PinOpenTitle());
            Assert.Contains(All(page).OfType<Label>(), label => label.Visible && label.Text == AgentStrings.PinOpenNote());
            Assert.False(page.ActiveControl is Button);
            Assert.All(choices, each => Assert.True(each.Parent!.ClientRectangle.Contains(each.Bounds), each.Text + each.Bounds));
            page.TypeAgain(byWindows: false);
            Assert.True(page.IsChoosing);
            Picture(page, $"lock-page-how-long-{language}");

            choices[0].PerformClick();
            Assert.Equal(0, closed);
            Assert.False(page.IsChoosing);
            Assert.True(box.Visible && button.Visible);
            Assert.Contains(All(page).OfType<Label>(), label => label.Visible && label.Text == AgentStrings.ServiceNotAnswering());

            box.Text = "4821";
            button.PerformClick();
            choices[2].PerformClick();
            Assert.Equal(1, closed);
            Assert.Equal([PinOpenChoice.minutes_15, PinOpenChoice.until_locked], chosen);
            Assert.Equal(["4821", "4821", "4821", "4821"], asked);
        }
        finally
        {
            page.AllowCloseAndClose();
        }
    }

    private static IEnumerable<Control> All(Control parent) =>
        parent.Controls.Cast<Control>().SelectMany(child => All(child).Prepend(child));

    private static void Picture(Form page, string name)
    {
        if (Environment.GetEnvironmentVariable("OSRA_PICTURES") is not { Length: > 0 } folder) return;
        Directory.CreateDirectory(folder);
        page.Refresh();
        Application.DoEvents();
        Thread.Sleep(500);
        // From the screen: DrawToBitmap turns the letters round on a right-to-left page.
        using var picture = new Bitmap(page.Width, page.Height);
        using (var graphics = Graphics.FromImage(picture)) graphics.CopyFromScreen(page.Location, Point.Empty, page.Size);
        picture.Save(Path.Combine(folder, name + ".png"));
    }
}
