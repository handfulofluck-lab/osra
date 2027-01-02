using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using FamilyShield.Agent.Services;
using OSRA.Service.LockScreen;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>Where the parts of the lock page lie on a small screen, in each language. The page is never shown here.</summary>
[Collection("The lock page")]
public sealed class LockPageLayoutTests
{
    // Mutants: the small buttons of before; a panel of one height, which hides the second row.
    [Theory]
    [InlineData("en")]
    [InlineData("ar")]
    [InlineData("fr")]
    [InlineData("tr")]
    [InlineData("ur")]
    [InlineData("id")]
    [InlineData("ms")]
    public void EachButtonIsLargeEnoughAndOnTheScreen(string language)
    {
        Exception? failed = null;
        var thread = new Thread(() =>
        {
            CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo(language);
            try
            {
                LockOverlay.Own = new OwnScreen { StartLoop = _ => { }, Toggle = _ => { }, Sos = () => { } };
                using var page = new LockOverlay.OverlayForm(() => { }, _ => Task.FromResult<PinReply>(PinAnswer.Wrong),
                    AgentStrings.OverlayLockedTitle(), AgentStrings.OverlayLockedMessage(), new Rectangle(0, 0, 1024, 768), showPinInput: true);
                page.ShowAids([Aid.narrator, Aid.magnifier]);
                foreach (var part in All(page).OfType<ButtonBase>()) part.Visible = true;
                Look(page, buttons: 5, gone: []);
                page.Help(speaks: false);
                // The number keys instead of Windows' three programs.
                Look(page, buttons: 12, gone: [AgentStrings.Accessibility(), AgentStrings.AidNarrator(), AgentStrings.AidMagnifier(), AgentStrings.AidKeyboard()]);
            }
            catch (Exception ex)
            {
                failed = ex;
            }
            finally
            {
                LockOverlay.Own = null;
            }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        Assert.True(failed is null, failed?.ToString());
    }

    private static void Look(Control page, int buttons, string[] gone)
    {
        page.PerformLayout();
        var parts = All(page).Where(part => part is (ButtonBase or TextBox) && !gone.Contains(part.Text)).ToList();
        Assert.True(parts.OfType<ButtonBase>().Count() >= buttons, $"{parts.Count} parts");
        var places = parts.Select(part => (Part: part, Place: On(page, part))).ToList();
        foreach (var (part, place) in places)
        {
            Assert.True(new Rectangle(0, 0, 1024, 768).Contains(place), $"{part.Text}: {place}");
            if (part is ButtonBase) Assert.True(place is { Height: >= 48, Width: >= 48 } && part.Font.SizeInPoints >= 12, $"{part.Text}: {place}, {part.Font}");
            foreach (var other in places) Assert.True(other.Part == part || !other.Place.IntersectsWith(place), $"{part.Text} {place} over {other.Part.Text} {other.Place}");
        }
    }

    // The part of it that its parents let a person see.
    private static Rectangle On(Control page, Control part)
    {
        var place = part.Bounds;
        for (var above = part.Parent; above is not null && above != page; above = above.Parent)
        {
            place = Rectangle.Intersect(place, new Rectangle(Point.Empty, above.ClientSize));
            place.Offset(above.Location);
        }
        Assert.Equal(part.Size, place.Size);
        return place;
    }

    private static IEnumerable<Control> All(Control parent) =>
        parent.Controls.Cast<Control>().SelectMany(child => All(child).Prepend(child));
}
