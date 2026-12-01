using Xunit;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class PrefetchedClipTests
{
    private sealed class Clip : IDisposable
    {
        public int DisposeCount { get; private set; }
        public void Dispose() => DisposeCount++;
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task TakingNextSentenceUsesTheSameSynthesis(bool alreadyReady)
    {
        var render = new TaskCompletionSource<Clip?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var clip = new Clip();
        int starts = 0;
        var pending = new PrefetchedClip<Clip>(_ =>
        {
            starts++;
            return render.Task;
        });
        if (alreadyReady) render.SetResult(clip);
        Assert.Equal(alreadyReady, pending.IsReady);

        var taking = pending.TakeAsync(CancellationToken.None);
        if (!alreadyReady) render.SetResult(clip);

        Assert.Same(clip, await taking);
        Assert.Equal(1, starts);
        Assert.Equal(0, clip.DisposeCount);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task SkippingCancelsObsoleteSynthesisAndReleasesItsLateResult(bool alreadyTaken)
    {
        var render = new TaskCompletionSource<Clip?>(TaskCreationOptions.RunContinuationsAsynchronously);
        CancellationToken synthesis = default;
        var obsolete = new PrefetchedClip<Clip>(ct =>
        {
            synthesis = ct;
            return render.Task;
        });
        using var playback = new CancellationTokenSource();
        Task finished = alreadyTaken ? obsolete.TakeAsync(playback.Token) : obsolete.DiscardAsync();
        if (alreadyTaken) playback.Cancel();
        Assert.True(synthesis.IsCancellationRequested);

        // The next sentence can become playable before the canceled engine returns.
        var target = new Clip();
        var next = new PrefetchedClip<Clip>(_ => Task.FromResult<Clip?>(target));
        Assert.Same(target, await next.TakeAsync(CancellationToken.None));
        var late = new Clip();
        render.SetResult(late);
        if (alreadyTaken) await Assert.ThrowsAnyAsync<OperationCanceledException>(() => finished);
        else await finished;
        Assert.Equal(1, late.DisposeCount);
        Assert.Equal(0, target.DisposeCount);
    }

    [Fact]
    public async Task FailedLookaheadLeavesTheForegroundFreeToRetry()
    {
        var failed = new PrefetchedClip<Clip>(_ => Task.FromResult<Clip?>(null));
        Assert.False(failed.IsReady);
        Assert.Null(await failed.TakeAsync(CancellationToken.None));
    }
}
