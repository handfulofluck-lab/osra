using System.Drawing;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1133: the lock page when the service gives no answer. There is one page in this program, so the classes that look at it take
/// turns: while <see cref="LockOverlay.Own"/> is set here, another class would wait for a page thread that never starts.
/// </summary>
[Collection("The lock page")]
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

    // Mutants: take the first voice there is; go by the whole number, so an Egyptian voice doesn't read Arabic; stop at one that
    // this Windows doesn't know.
    [Theory]
    [InlineData("409;9", "en", true)]
    [InlineData("409;9", "ar", false)]
    [InlineData("c01", "ar", true)]
    [InlineData("40C", "fr", true)]
    [InlineData("0;zz;420", "ur", true)]
    [InlineData("", "en", false)]
    public void OnlyAVoiceOfThePagesLanguageSpeaks(string languages, string language, bool good) =>
        Assert.Equal(good, PageVoice.Speaks(languages, language));

    // OSRA shows English words on a German Windows. Mutant: look for a German voice.
    [Theory]
    [InlineData("de-DE", "en")]
    [InlineData("ar-EG", "ar")]
    [InlineData("ms-MY", "ms")]
    public void TheVoiceBelongsToTheWordsOnThePage(string windows, string language) =>
        Assert.Equal(language, PageVoice.LanguageOf(CultureInfo.GetCultureInfo(windows)));

    // Without Windows' own programs. Mutants: a number that is said; keys that do nothing, also while the field is shut; a key
    // that takes the keys away from the PIN field; keys that look switched on while the field is shut, or stay off; a button for
    // the voice where there is none; no sentence about it. And with the three times (osra#2248): the number keys stay below
    // them; the question how long is only shown; no keys after going back.
    [Theory]
    [InlineData("en")]
    [InlineData("ar")]
    [InlineData("fr")]
    public void ThePageHelpsByItself(string language) => OnItsOwnThread(() =>
    {
        CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo(language);
        var said = new List<string>();
        void Hear(string words) => said.Add(words);
        PageVoice.Said += Hear;
        LockOverlay.Own = new OwnScreen { StartLoop = _ => { }, Toggle = _ => { }, Sos = () => { } };
        try
        {
            var answer = PinAnswer.Wrong;
            using var page = new LockOverlay.OverlayForm(() => { }, _ => Task.FromResult<PinReply>(answer), Choose,
                AgentStrings.OverlayLockedTitle(), AgentStrings.OverlayLockedMessage(), Screen.PrimaryScreen!.Bounds, showPinInput: true);
            page.Show();
            try
            {
                page.ShowAids([Aid.keyboard]);
                page.Help(speaks: true);
                Picture(page, $"lock-page-help-{language}");
                Assert.DoesNotContain(All(page).OfType<CheckBox>(), choice => choice.Visible && choice.Text != AgentStrings.ReadAloud());
                Assert.DoesNotContain(All(page).OfType<Button>(), button => button.Visible && button.Text == AgentStrings.Accessibility());
                var aloud = All(page).OfType<CheckBox>().Any(choice => choice.Visible);
                Assert.NotEqual(aloud, All(page).OfType<Label>().Any(label => label.Visible && label.Text == AgentStrings.NoVoice()));

                var box = Assert.Single(All(page).OfType<TextBox>());
                var keys = All(page).OfType<LockOverlay.OverlayForm.NumberKey>().ToArray();
                Assert.Equal(11, keys.Length);
                Assert.All(keys, key => Assert.False(key.CanSelect || key.TabStop));
                foreach (var digit in "48210") keys.Single(key => key.Text == $"{digit}").Press();
                Assert.Equal("48210", box.Text);
                keys.Single(key => !char.IsAsciiDigit(key.Text[0])).Press();
                Assert.Equal("4821", box.Text);
                box.ReadOnly = true;
                keys[0].Press();
                Assert.Equal("4821", box.Text);
                box.ReadOnly = false;

                page.TypeAgain(byWindows: true);
                Assert.All(keys, key => Assert.False(key.Enabled));
                WaitUntilOpen(box);
                Assert.All(keys, key => Assert.True(key.Enabled));
                keys[0].Press();
                Assert.Equal(1, box.TextLength);

                All(page).OfType<Button>().Single(button => button.Text == AgentStrings.OverlayUnlockButton()).PerformClick();
                Assert.Contains(All(page).OfType<Label>(), label => label.Visible && label.Text == AgentStrings.PinWrong());
                // Where the machine has no loudspeaker nothing is said, and then there is nothing to look at here.
                Assert.DoesNotContain(said, words => words.Any(char.IsDigit));
                if (!aloud) Assert.Empty(said);

                answer = PinAnswer.Right;
                All(page).OfType<Button>().Single(button => button.Text == AgentStrings.OverlayUnlockButton()).PerformClick();
                Assert.True(page.IsChoosing);
                Assert.DoesNotContain(keys, key => key.Visible);
                var times = All(page).OfType<Button>().Where(each => each.Visible).ToArray();
                Assert.Equal(3, times.Length);
                Assert.All(times, each => Assert.True(each.Height >= 44 && each.Parent!.ClientRectangle.Contains(each.Bounds), each.Text + each.Bounds));
                if (said.Count > 0) Assert.Contains($"{AgentStrings.PinOpenTitle()} {AgentStrings.PinOpenNote()}", said);
                Picture(page, $"lock-page-help-how-long-{language}");

                times[0].PerformClick(); // it can't be stored
                Assert.False(page.IsChoosing);
                Assert.All(keys, key => Assert.True(key.Visible));
                Assert.Same(box, page.ActiveControl);
            }
            finally
            {
                page.AllowCloseAndClose();
            }
        }
        finally
        {
            LockOverlay.Own = null;
            PageVoice.Said -= Hear;
        }
    });

    // A right PIN that somebody starts to type while the field is shut. Mutants: ask the service with the rest; count what was typed
    // before the field opened as nothing; keep refusing after that one time, after the field was emptied, or after an entry that
    // was over before the field opened; forget it in a new window of the same page.
    [Fact]
    public void ThePartOfAPinIsNeverATry() => OnItsOwnThread(() =>
    {
        var asked = new List<string>();
        using var page = new LockOverlay.OverlayForm(() => { }, entered =>
        {
            asked.Add(entered);
            return Task.FromResult<PinReply>(PinAnswer.Wrong);
        }, Choose, AgentStrings.OverlayLockedTitle(), AgentStrings.OverlayLockedMessage(), Screen.PrimaryScreen!.Bounds, showPinInput: true);
        page.Show();
        try
        {
            var box = Assert.Single(All(page).OfType<TextBox>());
            var unlock = All(page).OfType<Button>().Single(button => button.Text == AgentStrings.OverlayUnlockButton());
            bool SaysAgain() => All(page).OfType<Label>().Any(label => label.Text == AgentStrings.PinTypeAgain());

            page.TypeAgain(byWindows: true);
            Type(box, "48");
            WaitUntilOpen(box);
            Type(box, "2137");
            Assert.Equal("2137", box.Text);
            Assert.False(SaysAgain());
            unlock.PerformClick();
            Assert.Empty(asked);
            Assert.Equal("", box.Text);
            Assert.True(SaysAgain());
            Assert.False(box.ReadOnly);
            // At once, and only that one time.
            Type(box, "482137");
            unlock.PerformClick();
            Assert.Equal(["482137"], asked);

            // The person empties the field and starts anew.
            page.TypeAgain(byWindows: true);
            Type(box, "4");
            WaitUntilOpen(box);
            Type(box, "82\b\b482137");
            unlock.PerformClick();
            Assert.Equal(2, asked.Count);

            // The whole entry was over before the field opened: the page says so, and the next one counts.
            page.TypeAgain(byWindows: true);
            Type(box, "482137");
            unlock.PerformClick();
            Assert.True(SaysAgain());
            WaitUntilOpen(box);
            Type(box, "482137");
            unlock.PerformClick();
            Assert.Equal(["482137", "482137", "482137"], asked);

            // A switch without a key: nothing is refused.
            page.TypeAgain(byWindows: true);
            WaitUntilOpen(box);
            Type(box, "482137");
            unlock.PerformClick();
            Assert.Equal(4, asked.Count);
        }
        finally
        {
            page.AllowCloseAndClose();
        }
    });

    // Mutant: the new window for other words asks the service with the part that it took over.
    [Fact]
    public void ANewWindowOfTheSamePageKnowsThatAPartIsMissing()
    {
        var asked = 0;
        Task<PinReply> Check(string _)
        {
            asked++;
            return Task.FromResult<PinReply>(PinAnswer.Wrong);
        }
        try
        {
            LockOverlay.Show(LockReason.Parent, "pause", "m", Check, Choose);
            LockOverlay.OnPages(pages => { pages[0].Typed = "48"; return pages[0].Missed = true; });
            LockOverlay.Show(LockReason.Parent, "lock", "m", Check, Choose);
            Assert.Equal("48", LockOverlay.OnPages(pages => pages[0].Typed));
            LockOverlay.OnPages(pages => { All(pages[0]).OfType<Button>().Single(button => button.Text == AgentStrings.OverlayUnlockButton()).PerformClick(); return 0; });
            Assert.Equal("", LockOverlay.OnPages(pages => pages[0].Typed));
            Assert.Equal(0, asked);
        }
        finally
        {
            LockOverlay.HideAll();
        }
    }

    // The window is there, and none of its parts has the keys. Mutants: always the PIN field; a button that can't have them;
    // empty or select what is typed; put the next character in another place; say that all is well.
    [Fact]
    public void ThePageGivesTheKeysBackToThePartThatHadThem() => OnItsOwnThread(() =>
    {
        using var page = new LockOverlay.OverlayForm(() => { }, _ => Task.FromResult<PinReply>(PinAnswer.Wrong), Choose,
            "t", "m", Screen.PrimaryScreen!.Bounds, showPinInput: true);
        page.Show();
        try
        {
            var box = Assert.Single(All(page).OfType<TextBox>());
            var unlock = Assert.Single(All(page).OfType<Button>(), each => each.Visible);
            box.Focus();
            Type(box, "48");
            Assert.True(page.APartHasTheKeys);
            SetFocus(IntPtr.Zero);
            Assert.False(page.APartHasTheKeys);
            page.TakeTheKeysBack();
            Assert.True(box.Focused && page.APartHasTheKeys);
            Type(box, "21");
            Assert.Equal("4821", box.Text);

            unlock.Focus();
            SetFocus(IntPtr.Zero);
            page.TakeTheKeysBack();
            Assert.True(unlock.Focused && page.APartHasTheKeys);

            SetFocus(IntPtr.Zero);
            unlock.Enabled = false; // the service is being asked
            page.TakeTheKeysBack();
            Assert.True(box.Focused);
            Assert.Equal("4821", box.Text);
            Assert.Equal(0, box.SelectionLength);

            // The place of the next character, and what the person has marked.
            box.Select(1, 0);
            SetFocus(IntPtr.Zero);
            page.TakeTheKeysBack();
            Type(box, "7");
            Assert.Equal("47821", box.Text);
            box.Select(1, 2);
            SetFocus(IntPtr.Zero);
            page.TakeTheKeysBack();
            Assert.Equal((1, 2), (box.SelectionStart, box.SelectionLength));
            Type(box, "9");
            Assert.Equal("4921", box.Text);
        }
        finally
        {
            page.AllowCloseAndClose();
        }
    });

    // While a parent chooses for how long, the PIN field is hidden and the three buttons can be off. Mutants: give the keys to
    // the hidden PIN field; call the heading a button; leave a button that a person was on.
    [Fact]
    public void TheHeadingGetsTheKeysBackWhileAParentChooses() => OnItsOwnThread(() =>
    {
        var answer = new TaskCompletionSource<bool>();
        using var page = new LockOverlay.OverlayForm(() => { }, _ => Task.FromResult<PinReply>(PinAnswer.Right), _ => answer.Task,
            "t", "m", Screen.PrimaryScreen!.Bounds, showPinInput: true);
        page.Show();
        try
        {
            var box = Assert.Single(All(page).OfType<TextBox>());
            box.Text = "4821";
            Assert.Single(All(page).OfType<Button>(), each => each.Visible).PerformClick();
            Assert.True(page.IsChoosing);
            SetFocus(IntPtr.Zero);
            Assert.Equal("the heading", page.TakeTheKeysBack());
            Assert.True(page.APartHasTheKeys);

            var choices = All(page).OfType<Button>().Where(each => each.Visible).ToArray();
            choices[1].Focus();
            SetFocus(IntPtr.Zero);
            Assert.Equal("a button", page.TakeTheKeysBack());
            Assert.True(choices[1].Focused);

            choices[1].PerformClick(); // the service is being asked
            Assert.All(choices, each => Assert.False(each.Enabled));
            SetFocus(IntPtr.Zero);
            Assert.Equal("the heading", page.TakeTheKeysBack());
            Assert.True(page.APartHasTheKeys);
            Assert.False(box.Focused);
        }
        finally
        {
            page.AllowCloseAndClose();
        }
    });

    [DllImport("user32.dll")]
    private static extern IntPtr SetFocus(IntPtr window);

    [DllImport("user32.dll", EntryPoint = "SendMessageW")]
    private static extern IntPtr SendMessage(IntPtr window, uint message, nint first, nint second);

    // As a keyboard does it, so a field that is shut refuses it by itself.
    private static void Type(TextBox box, string keys)
    {
        foreach (var key in keys) SendMessage(box.Handle, 0x0102, key, 1);
    }

    private static void WaitUntilOpen(TextBox box)
    {
        var watch = System.Diagnostics.Stopwatch.StartNew();
        while (box.ReadOnly && watch.Elapsed < TimeSpan.FromSeconds(30))
        {
            Application.DoEvents();
            Thread.Sleep(20);
        }
        Assert.False(box.ReadOnly);
    }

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
            Assert.All(choices, each => Assert.True(each.Height >= 44, each.Text + each.Bounds)); // for a finger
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
