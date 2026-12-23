using Yuyue.Core;

namespace Yuyue.Speech;

/// <summary>
/// Manages saved user reference <see cref="VoiceCard"/> entries (6–10s reference clips + transcripts)
/// for cloud zero-shot cloning (e.g. ElevenLabs / Fish Audio) and cleans up legacy ZipVoice folders.
/// </summary>
public sealed class LiveVoiceModel
{
    private readonly YuyueCore _core;
    private readonly string _dataDir;

    public LiveVoiceModel(YuyueCore core, string dataDir)
    {
        _core = core;
        _dataDir = dataDir;
        CleanupLegacyModels();
    }

    public IReadOnlyList<VoiceCard> GetClonedCards()
    {
        try { return _core.CardsCloned(); } catch { return Array.Empty<VoiceCard>(); }
    }

    public void CleanupLegacyModels()
    {
        try
        {
            string[] legacyDirs =
            [
                Path.Combine(_dataDir, "models", "live-zipvoice-1"),
                Path.Combine(_dataDir, "models", "voices-1"),
            ];
            foreach (string dir in legacyDirs)
            {
                if (Directory.Exists(dir)) Directory.Delete(dir, true);
            }
        }
        catch { }
    }
}
