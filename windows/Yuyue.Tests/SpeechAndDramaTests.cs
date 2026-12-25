using System.Buffers.Binary;
using Xunit;
using Yuyue.Core;
using Yuyue.Reader;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class SpeechAndDramaTests : IDisposable
{
    private readonly string _tempDir;

    public SpeechAndDramaTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"yuyue-speech-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void VoiceTapDsp_HighPassAttenuatesSubBassAndSoftCeilingCapsPeaks()
    {
        var dsp = new VoiceTapDsp(gain: 1.0f, clearer: true);
        dsp.Prepare(48_000, 1);

        // 30 Hz sine wave should be noticeably attenuated by 80 Hz 2nd-order HPF
        float[] lowFreq = new float[48_000];
        for (int i = 0; i < lowFreq.Length; i++)
            lowFreq[i] = 0.04f * MathF.Sin(2f * MathF.PI * 30f * i / 48_000f);

        float rmsBefore = Rms(lowFreq.AsSpan(12_000));
        dsp.ProcessInterleaved(lowFreq);
        float rmsAfter = Rms(lowFreq.AsSpan(12_000));
        Assert.True(rmsAfter < rmsBefore * 0.4f, $"Expected 30 Hz HPF attenuation, before={rmsBefore}, after={rmsAfter}");

        // Huge gain spikes must be soft-limited to <= 1.0 via -1 dBFS tanh soft ceiling
        var hot = new VoiceTapDsp(gain: 10.0f, clearer: false);
        hot.Prepare(48_000, 1);
        float[] loud = [0.1f, -0.1f, 0.5f, -0.9f];
        hot.ProcessInterleaved(loud);
        Assert.True(MathF.Abs(loud[0]) < 0.99f && MathF.Abs(loud[0]) > 0.89f, $"Expected smooth soft clip for 1.0 input, got {loud[0]}");
        foreach (var s in loud)
            Assert.True(MathF.Abs(s) <= 1.0f, $"Sample exceeded soft ceiling: {s}");
    }

    [Fact]
    public void VoiceTapDsp_MeasureLoudnessAndProcessWavRoundTrip()
    {
        string srcWav = Path.Combine(_tempDir, "quiet.wav");
        string dstWav = Path.Combine(_tempDir, "processed.wav");

        // Create 1 second of 1 kHz tone at -34 dBFS (~0.02 amplitude)
        const int sr = 24_000;
        byte[] pcm = new byte[sr * 2];
        for (int i = 0; i < sr; i++)
        {
            short v = (short)Math.Round(0.02 * 32767.0 * Math.Sin(2.0 * Math.PI * 1000.0 * i / sr));
            pcm[i * 2] = (byte)(v & 0xFF);
            pcm[i * 2 + 1] = (byte)((v >> 8) & 0xFF);
        }
        File.WriteAllBytes(srcWav, CloudVoiceService.WrapPcm16MonoInWav(pcm, sr));

        float gain = VoiceTapDsp.MeasureLoudnessFromWav(srcWav);
        // -20 dBFS target vs ~-37 dBFS RMS -> boosted, clamped <= +12 dB (~3.98x)
        Assert.InRange(gain, 1.5f, 4.05f);

        bool ok = VoiceTapDsp.ProcessWavFile(srcWav, dstWav, gain, clearer: true);
        Assert.True(ok);
        Assert.True(File.Exists(dstWav));
        Assert.True(Aligner.TryReadWavInfo(dstWav, out var outInfo));
        Assert.Equal(sr, outInfo.SampleRate);
        Assert.Equal(1, outInfo.Channels);
        Assert.Equal(sr, outInfo.SampleCount);
    }

    [Fact]
    public void AudioPlayer_TrimsLongPcmTailsAndPreservesQuietSpeechAndWavChunks()
    {
        const int rate = 24_000;
        short[] samples = new short[rate * 3];
        samples.AsSpan(0, rate / 4).Fill(6500);
        samples.AsSpan(rate * 9 / 10, rate / 10).Fill(-98);
        byte[] pcm = new byte[samples.Length * 2];
        Buffer.BlockCopy(samples, 0, pcm, 0, pcm.Length);
        byte[] padded = CloudVoiceService.WrapPcm16MonoInWav(pcm, rate);
        ReadOnlySpan<byte> metadata = "JUNK\u0002\0\0\0ok"u8;
        byte[] withMetadata = [..padded, ..metadata];
        BinaryPrimitives.WriteInt32LittleEndian(withMetadata.AsSpan(4), withMetadata.Length - 8);

        byte[] trimmed = AudioPlayer.TrimExcessTrailingSilence(withMetadata);
        using var stream = new MemoryStream(trimmed);
        Assert.True(Aligner.TryReadWavInfo(stream, out var wav));
        Assert.Equal(rate * 115 / 100, wav.SampleCount);
        var (heard, _) = AudioPlayer.DecodeWavPcm16Mono(trimmed);
        Assert.Equal((short)0, heard[rate / 2]);
        Assert.Equal((short)-98, heard[rate - 1]);
        Assert.True(trimmed.AsSpan(trimmed.Length - metadata.Length).SequenceEqual(metadata));
        Assert.Equal(trimmed.Length - 8, BinaryPrimitives.ReadInt32LittleEndian(trimmed.AsSpan(4)));
        Assert.Equal(pcm.Length, BinaryPrimitives.ReadInt32LittleEndian(withMetadata.AsSpan(40)));

        byte[] natural = CloudVoiceService.WrapPcm16MonoInWav(pcm[..(rate * 5 / 2)], rate);
        Assert.Same(natural, AudioPlayer.TrimExcessTrailingSilence(natural));
        byte[] silent = CloudVoiceService.WrapPcm16MonoInWav(new byte[rate * 2], rate);
        Assert.Same(silent, AudioPlayer.TrimExcessTrailingSilence(silent));
    }

    [Fact]
    public void CastScriptWorker_NormalizeVoiceIdAndDefaultTroupeSlots()
    {
        Assert.Equal("card.b.01", CastScriptWorker.NormalizeVoiceId("card:card.b.01"));
        Assert.Equal("cloned.abc123", CastScriptWorker.NormalizeVoiceId("card:cloned.abc123"));
        Assert.Equal("card.b.02", CastScriptWorker.NormalizeVoiceId("card.b.02"));
        Assert.Equal("cloud.openai.nova", CastScriptWorker.NormalizeVoiceId("cloud.openai.nova"));
        Assert.Equal("sys.Microsoft Huihui", CastScriptWorker.NormalizeVoiceId("sys.Microsoft Huihui"));
        Assert.Equal("auto", CastScriptWorker.NormalizeVoiceId("auto"));

        var zh = CastScriptWorker.DefaultEdgeZhSlots;
        Assert.True(zh.Length >= 8);
        Assert.True(zh.Count(s => s.Gender == CharacterGender.M) >= 4);
        Assert.True(zh.Count(s => s.Gender == CharacterGender.F) >= 4);
        Assert.Contains(CloudTtsProvider.Moss, CloudVoiceService.AllProviders);
        Assert.Contains(CloudTtsProvider.Gemini, CloudVoiceService.AllProviders);
        Assert.Equal("gemini", CloudVoiceService.CompanionSharedProviderId(CloudTtsProvider.Gemini));

        Assert.True(CastScriptWorker.ShouldAutoAttribute(hasDialogue: true, doneChunks: 0, totalChunks: 2, alreadyFailed: false, authBlocked: false));
        Assert.True(CastScriptWorker.ShouldAutoAttribute(hasDialogue: true, doneChunks: 1, totalChunks: 2, alreadyFailed: false, authBlocked: false));
        Assert.False(CastScriptWorker.ShouldAutoAttribute(hasDialogue: false, doneChunks: 0, totalChunks: 1, alreadyFailed: false, authBlocked: false));
        Assert.False(CastScriptWorker.ShouldAutoAttribute(hasDialogue: true, doneChunks: 2, totalChunks: 2, alreadyFailed: false, authBlocked: false));
        Assert.False(CastScriptWorker.ShouldAutoAttribute(hasDialogue: true, doneChunks: 0, totalChunks: 0, alreadyFailed: false, authBlocked: false));
        Assert.False(CastScriptWorker.ShouldAutoAttribute(hasDialogue: true, doneChunks: 0, totalChunks: 2, alreadyFailed: true, authBlocked: false));
        Assert.False(CastScriptWorker.ShouldAutoAttribute(hasDialogue: true, doneChunks: 0, totalChunks: 2, alreadyFailed: false, authBlocked: true));
    }

    [Fact]
    public void AudioPlayer_ResampleMono16AndTranscriberTokenization()
    {
        short[] src = new short[240];
        for (int i = 0; i < src.Length; i++) src[i] = (short)(i * 100);
        short[] up = AudioPlayer.ResampleMono16(src, 24_000, 48_000);
        Assert.Equal(480, up.Length);
        Assert.Equal(src[0], up[0]);

        var words = new List<HeardWord>();
        WindowsTranscriber.DistributeTextIntoHeardWords("你好 world 呀", 10.0, 14.0, words);
        Assert.Equal(4, words.Count);
        Assert.Equal("你", words[0].Text);
        Assert.Equal("好", words[1].Text);
        Assert.Equal("world", words[2].Text);
        Assert.Equal("呀", words[3].Text);
        Assert.True(words[0].T0 >= 10.0 && words[^1].T1 <= 14.05);
    }

    [Fact]
    public void RustCore_CastConfigSectionPlanAndScriptRoundTrip()
    {
        string libDir = Path.Combine(_tempDir, "cast-lib");
        Directory.CreateDirectory(libDir);
        string epub = TestPaths.Fixture("books", "beiying.epub");
        Assert.True(File.Exists(epub));

        using var core = YuyueCore.Open(libDir, "yuyue-tests", "windows");
        var book = core.ImportBook(epub);

        var cfg = new CastConfig(
            Enabled: true,
            Mode: CastMode.Troupe,
            TroupePreset: "cloud_director",
            NarratorVoice: "cloud.edge.zh-CN-YunxiNeural",
            DialogueVoice: null,
            SkipSpeechTags: true);
        core.CastSetConfig(book.Id, cfg);
        var loaded = core.CastConfig(book.Id);
        Assert.True(loaded.Enabled);
        Assert.Equal(CastMode.Troupe, loaded.Mode);
        Assert.Equal("cloud.edge.zh-CN-YunxiNeural", loaded.NarratorVoice);
        Assert.True(loaded.SkipSpeechTags);

        var plan = core.CastSectionPlan(book.Id, 0, CastScriptWorker.DefaultEdgeZhSlots, "cloud.edge.zh-CN-YunxiNeural");
        Assert.NotNull(plan);
        string exported = core.CastExportScript(book.Id);
        Assert.False(string.IsNullOrWhiteSpace(exported));
        uint matched = core.CastImportScript(book.Id, exported);
        Assert.True(matched >= 0);
    }

    [Fact]
    public void AudioPlayer_SmartRewindUsesCoreRuleAndRespectsStepModeAndHeardDuration()
    {
        Assert.Equal(
            AudioPlayer.SmartRewindTarget.ReplayCurrent,
            AudioPlayer.EvaluateSmartRewindTarget(stepMode: false, enabled: true, pausedSeconds: 90.0, heardSeconds: 2.0));
        Assert.Equal(
            AudioPlayer.SmartRewindTarget.PreviousSentence,
            AudioPlayer.EvaluateSmartRewindTarget(stepMode: false, enabled: true, pausedSeconds: 180.0, heardSeconds: 1.2));
        Assert.Equal(
            AudioPlayer.SmartRewindTarget.None,
            AudioPlayer.EvaluateSmartRewindTarget(stepMode: false, enabled: true, pausedSeconds: 89.9, heardSeconds: 0.0));
        Assert.Equal(
            AudioPlayer.SmartRewindTarget.None,
            AudioPlayer.EvaluateSmartRewindTarget(stepMode: false, enabled: false, pausedSeconds: 300.0, heardSeconds: 0.0));
        Assert.Equal(
            AudioPlayer.SmartRewindTarget.None,
            AudioPlayer.EvaluateSmartRewindTarget(stepMode: true, enabled: true, pausedSeconds: 300.0, heardSeconds: 0.0));
    }

    [Fact]
    public void RestReminderClock_CountsActiveReadingPausesWhenIdleOrSleepingSnoozesAndResets()
    {
        Assert.Equal(RestReminderClock.MinMinutes, RestReminderClock.ClampMinutes(1));
        Assert.Equal(RestReminderClock.MaxMinutes, RestReminderClock.ClampMinutes(999));

        var clock = new RestReminderClock(enabled: true, intervalMinutes: 20, skipDuringSleep: true, pauseAudioOnRemind: true);

        // Sleep timer active defers rest reminder accumulation when SkipDuringSleep is on.
        Assert.False(clock.Tick(600, isActiveSession: true, isForeground: true, isListening: true, isSleepArmed: true, secondsSinceActivity: 0));
        Assert.Equal(0, clock.ElapsedSeconds);

        // Active silent reading accumulates toward 20 min (1200 s).
        Assert.False(clock.Tick(600, isActiveSession: true, isForeground: true, isListening: false, isSleepArmed: false, secondsSinceActivity: 10));
        Assert.Equal(600, clock.ElapsedSeconds);
        Assert.Equal(10, clock.RemainingMinutesCeil);

        // Idle >= 180s pauses accumulation; >= 300s resets as a natural break.
        Assert.False(clock.Tick(100, isActiveSession: true, isForeground: true, isListening: false, isSleepArmed: false, secondsSinceActivity: 200));
        Assert.Equal(600, clock.ElapsedSeconds);
        Assert.False(clock.Tick(200, isActiveSession: true, isForeground: true, isListening: false, isSleepArmed: false, secondsSinceActivity: 400));
        Assert.Equal(0, clock.ElapsedSeconds);

        // Reach interval -> triggers banner once.
        Assert.True(clock.Tick(1200, isActiveSession: true, isForeground: true, isListening: false, isSleepArmed: false, secondsSinceActivity: 0));
        Assert.True(clock.BannerVisible);

        // Snooze schedules next reminder in 10 minutes (600 s remaining).
        clock.Snooze();
        Assert.False(clock.BannerVisible);
        Assert.Equal(RestReminderClock.SnoozeSeconds, clock.RemainingSeconds);

        // Reaching snooze deadline triggers again, acknowledge resets for next full cycle.
        Assert.True(clock.Tick(600, isActiveSession: true, isForeground: true, isListening: true, isSleepArmed: false, secondsSinceActivity: 500));
        Assert.True(clock.BannerVisible);
        clock.Acknowledge();
        Assert.False(clock.BannerVisible);
        Assert.Equal(0, clock.ElapsedSeconds);
    }

    private static float Rms(ReadOnlySpan<float> span)
    {
        double sum = 0;
        for (int i = 0; i < span.Length; i++) sum += span[i] * span[i];
        return (float)Math.Sqrt(sum / Math.Max(1, span.Length));
    }
}
