using Yuyue.Core;

namespace Yuyue.Speech;

/// <summary>
/// Confirms aligned audiobook sentences only after continuous playback crosses both
/// <see cref="SyncRow.T0Ms"/> and <see cref="SyncRow.T1Ms"/> without an intervening seek or jump.
/// </summary>
public sealed class AlignedPlaybackCoverage
{
    private readonly SyncRow[] _rows;
    private double? _start;
    private int _index;

    public AlignedPlaybackCoverage(IEnumerable<SyncRow>? rows)
    {
        _rows = rows is null
            ? []
            : rows.Where(r => (r.By == SyncBy.Auto || r.By == SyncBy.User) && r.T0Ms < r.T1Ms)
                  .OrderBy(r => r.T1Ms)
                  .ToArray();
    }

    public void Reset() => _start = null;

    public IReadOnlyList<SyncRow> Completed(double previous, double current, double maxStepSeconds = 1.2)
    {
        if (current == previous) return [];
        if (current < previous || current - previous > maxStepSeconds)
        {
            Reset();
            return [];
        }
        if (_start is null)
        {
            _start = previous;
            double prevMs = previous * 1000.0;
            _index = _rows.Length;
            for (int i = 0; i < _rows.Length; i++)
            {
                if (_rows[i].T1Ms > prevMs)
                {
                    _index = i;
                    break;
                }
            }
        }
        int first = _index;
        double curMs = current * 1000.0;
        while (_index < _rows.Length && _rows[_index].T1Ms <= curMs)
            _index++;
        if (_index == first) return [];
        double startMs = (_start ?? previous) * 1000.0;
        List<SyncRow>? result = null;
        for (int i = first; i < _index; i++)
        {
            if (_rows[i].T0Ms >= startMs)
            {
                result ??= [];
                result.Add(_rows[i]);
            }
        }
        return result is null ? [] : result;
    }
}
