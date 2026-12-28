using OSRA.Service;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#624: the clean-up of a removal begins when the service's process is gone.</summary>
public sealed class ServiceEndTests
{
    // Mutants: don't wait at all; wait once only.
    [Fact]
    public void TheCleanUpWaitsUntilTheServiceIsGone()
    {
        var waited = TimeSpan.Zero;
        Assert.True(ServiceEnd.WaitUntilGone(() => waited < TimeSpan.FromSeconds(10) ? 1 : 0, step => waited += step, ServiceEnd.Limit));
        Assert.Equal(TimeSpan.FromSeconds(10), waited);
    }

    // Mutant: wait for ever, and the removal hangs.
    [Fact]
    public void AServiceThatNeverEndsDoesNotHoldUpTheRemoval()
    {
        var waited = TimeSpan.Zero;
        Assert.False(ServiceEnd.WaitUntilGone(() => 1, step => waited += step, ServiceEnd.Limit));
        Assert.Equal(ServiceEnd.Limit, waited);
    }

    [Fact]
    public void NothingIsWaitedForWhenTheServiceIsGone() =>
        Assert.True(ServiceEnd.WaitUntilGone(() => 0, _ => Assert.Fail("It waited"), ServiceEnd.Limit));
}
