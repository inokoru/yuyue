namespace Yuyue.Speech;

/// <summary>A pending clip has one owner. Taking transfers it to playback, discarding releases even a late result.</summary>
internal sealed class PrefetchedClip<T> where T : class, IDisposable
{
    private readonly CancellationTokenSource _cancellation = new();
    private readonly Task<T?> _task;

    public PrefetchedClip(Func<CancellationToken, Task<T?>> prepare) => _task = prepare(_cancellation.Token);

    public bool IsReady => _task.IsCompletedSuccessfully && _task.Result is not null;

    public Task Completion => _task;

    public async Task<T?> TakeAsync(CancellationToken playback)
    {
        using (_cancellation)
        using (playback.Register(_cancellation.Cancel))
        {
            var clip = await _task;
            if (playback.IsCancellationRequested)
            {
                clip?.Dispose();
                playback.ThrowIfCancellationRequested();
            }
            return clip;
        }
    }

    public async Task DiscardAsync()
    {
        using (_cancellation)
        {
            _cancellation.Cancel();
            (await _task)?.Dispose();
        }
    }
}
