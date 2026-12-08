using System.Buffers.Binary;
using System.Text;
using Xunit;
using Yuyue.Core;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class AlignerTests : IDisposable
{
    private readonly string _tempDir;

    public AlignerTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"yuyue-aligner-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    private static string WriteSynthetic16kMonoWav(string path, short[] samples, bool includeJunkChunk)
    {
        using var fs = new FileStream(path, FileMode.Create, FileAccess.Write);
        using var bw = new BinaryWriter(fs, Encoding.ASCII);

        byte[] junkPayload = includeJunkChunk ? new byte[17] : []; // odd size tests RIFF 2-byte word-alignment padding
        int junkTotal = includeJunkChunk ? 8 + junkPayload.Length + (junkPayload.Length & 1) : 0;
        int dataBytes = samples.Length * 2;
        int riffSize = 4 + (8 + 16) + junkTotal + (8 + dataBytes);

        bw.Write(Encoding.ASCII.GetBytes("RIFF"));
        bw.Write(riffSize);
        bw.Write(Encoding.ASCII.GetBytes("WAVE"));

        bw.Write(Encoding.ASCII.GetBytes("fmt "));
        bw.Write(16);
        bw.Write((ushort)1); // PCM
        bw.Write((ushort)1); // Mono
        bw.Write(16_000);    // 16 kHz
        bw.Write(32_000);    // ByteRate
        bw.Write((ushort)2); // BlockAlign
        bw.Write((ushort)16);// BitsPerSample

        if (includeJunkChunk)
        {
            bw.Write(Encoding.ASCII.GetBytes("JUNK"));
            bw.Write(junkPayload.Length);
            bw.Write(junkPayload);
            if ((junkPayload.Length & 1) != 0) bw.Write((byte)0);
        }

        bw.Write(Encoding.ASCII.GetBytes("data"));
        bw.Write(dataBytes);
        byte[] pcm = new byte[dataBytes];
        for (int i = 0; i < samples.Length; i++)
            BinaryPrimitives.WriteInt16LittleEndian(pcm.AsSpan(i * 2, 2), samples[i]);
        bw.Write(pcm);

        return path;
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void TryReadWavInfo_ParsesStandardAndOddJunkChunkHeaders(bool includeJunk)
    {
        var samples = new short[16_000]; // 1.0 s
        string wav = WriteSynthetic16kMonoWav(Path.Combine(_tempDir, $"hdr-{includeJunk}.wav"), samples, includeJunk);

        Assert.True(Aligner.TryReadWavInfo(wav, out var info));
        Assert.Equal((ushort)1, info.AudioFormat);
        Assert.Equal((ushort)1, info.Channels);
        Assert.Equal(16_000, info.SampleRate);
        Assert.Equal((ushort)16, info.BitsPerSample);
        Assert.Equal(16_000L, info.SampleCount);
        Assert.Equal(32_000L, info.DataBytes);
    }

    [Fact]
    public void ComputeLevels_And_CoreAudiobookSpeech_DetectVoiceActivitySegment()
    {
        // Build 6.0 seconds @ 16 kHz: 1.5s silence -> 3.0s 440Hz tone (-6 dBFS) -> 1.5s silence
        const int sr = Aligner.SampleRate;
        var samples = new short[6 * sr];
        int speechStart = (int)(1.5 * sr);
        int speechEnd = (int)(4.5 * sr);
        for (int i = speechStart; i < speechEnd; i++)
        {
            samples[i] = (short)(Math.Sin(2.0 * Math.PI * 440.0 * i / sr) * 16_384.0);
        }

        string wav = WriteSynthetic16kMonoWav(Path.Combine(_tempDir, "vad.wav"), samples, includeJunkChunk: true);
        float[] levels = Aligner.ComputeLevels(wav, CancellationToken.None);

        // 6.0s / 0.030s = 200 frames
        Assert.Equal(200, levels.Length);
        Assert.True(levels[10] < -70f, $"Silence frame should be < -70 dB, got {levels[10]}");
        Assert.True(levels[100] > -12f, $"440 Hz tone frame should be > -12 dB, got {levels[100]}");
        Assert.True(levels[185] < -70f, $"Trailing silence frame should be < -70 dB, got {levels[185]}");

        // Feed into Rust core's real VAD pipeline to verify FFI + speech-span detection end-to-end
        string libDir = Path.Combine(_tempDir, "core-lib");
        Directory.CreateDirectory(libDir);
        using var core = YuyueCore.Open(libDir, "yuyue-tests", "windows");
        var spans = core.AudiobookSpeech(levels, 0.03, 0.0);
        Assert.NotEmpty(spans);
        Assert.InRange(spans[0].T0, 1.0, 2.0);
        Assert.InRange(spans[0].T1, 4.0, 5.0);
    }

    [Fact]
    public void SyncedListening_ReadsBackAcrossDevices_AndNudgeUpdatesMapAndPropagatesBack()
    {
        string dirA = Path.Combine(_tempDir, "peer-a");
        string dirB = Path.Combine(_tempDir, "win-b");
        Directory.CreateDirectory(dirA);
        Directory.CreateDirectory(dirB);

        using var peerA = YuyueCore.Open(dirA, "peer-mac", "mac");
        using var winB = YuyueCore.Open(dirB, "win-pc", "windows");

        var synced = new Listening(
            Recording: "rec-sync-1",
            Book: "book-sync-1",
            Sentences:
            [
                new ListenSentence(1u, 0u, 3.0, 5.0, 0.92f, false),
                new ListenSentence(1u, 1u, 5.0, 8.5, 0.88f, false),
                new ListenSentence(1u, 2u, -1.0, -1.0, 0.0f, false),
                new ListenSentence(2u, 0u, 9.0, 12.0, 0.95f, false),
            ],
            Sections:
            [
                new SectionFit(1u, 3u, 0.6f, 1u, 0u),
                new SectionFit(2u, 1u, 0.95f, 0u, 0u),
            ],
            Intro: 3.0,
            Through: 12.0,
            IntroSkipped: false,
            MadeMs: 1_762_000_000_000L,
            Took: 42.5);

        peerA.SaveListening(synced);

        // Sync peer A -> Windows B
        string toWin = peerA.ExportChanges(winB.SyncVersion());
        Assert.True(winB.ImportChanges(toWin) > 0);

        // Windows reads back synced Listening + ListenPair + derived SyncMap without any local work.json
        var readBack = AudiobookWork.ReadSyncedListening(winB, "rec-sync-1");
        Assert.NotNull(readBack);
        Assert.Equal("book-sync-1", readBack!.Book);
        Assert.Equal(4, readBack.Sentences.Length);
        Assert.Equal(1_762_000_000_000L, readBack.MadeMs);
        Assert.Equal(42.5, readBack.Took);

        var (resolvedPair, resolvedListening, resolvedMap) = AudiobookWork.ResolvePairedTimelineForBook(winB, "book-sync-1");
        Assert.NotNull(resolvedPair);
        Assert.Equal("rec-sync-1", resolvedPair!.Recording);
        Assert.True(resolvedPair.Made);
        Assert.NotNull(resolvedListening);
        Assert.NotNull(resolvedMap);
        Assert.Equal(4, resolvedMap!.Rows.Length);
        Assert.Equal(5000u, resolvedMap.Rows[1].T0Ms);
        string fpBefore = AudiobookWork.BuildTimelineFingerprint("rec-sync-1", resolvedListening, resolvedMap);

        // Fine-tuning nudge on Windows updates BOTH local derived SyncMap and synced Listening CRDT
        var nudgedMap = AudiobookWork.NudgeSentenceStart(winB, "rec-sync-1", 1u, 1u, 4.6);
        Assert.NotNull(nudgedMap);
        var nudgedRow = Assert.Single(nudgedMap!.Rows, r => r.Section == 1u && r.Sentence == 1u);
        Assert.Equal(4600u, nudgedRow.T0Ms);
        Assert.Equal(SyncBy.User, nudgedRow.By);

        var winUpdated = AudiobookWork.ReadSyncedListening(winB, "rec-sync-1");
        Assert.NotNull(winUpdated);
        Assert.NotEqual(fpBefore, AudiobookWork.BuildTimelineFingerprint("rec-sync-1", winUpdated, nudgedMap));
        var prevSent = Assert.Single(winUpdated!.Sentences, s => s.Section == 1u && s.Sentence == 0u);
        var movedSent = Assert.Single(winUpdated.Sentences, s => s.Section == 1u && s.Sentence == 1u);
        Assert.Equal(4.6, prevSent.End, precision: 3);
        Assert.Equal(4.6, movedSent.Start, precision: 3);
        Assert.True(movedSent.Adjusted);

        // Sync Windows B -> peer A and confirm peer A receives the hand-adjusted timestamp
        string toPeer = winB.ExportChanges(peerA.SyncVersion());
        Assert.True(peerA.ImportChanges(toPeer) > 0);

        var peerUpdated = AudiobookWork.ReadSyncedListening(peerA, "rec-sync-1");
        Assert.NotNull(peerUpdated);
        var peerMoved = Assert.Single(peerUpdated!.Sentences, s => s.Section == 1u && s.Sentence == 1u);
        Assert.Equal(4.6, peerMoved.Start, precision: 3);
        Assert.True(peerMoved.Adjusted);
    }

    [Fact]
    public void ClampSentenceEnds_PreventsOverlapAndPreservesUnreadEntries()
    {
        var input = new[]
        {
            new ListenSentence(2u, 0u, 10.0, 12.0, 0.9f, false),
            new ListenSentence(1u, 1u, 4.5, 9.0, 0.9f, true),
            new ListenSentence(1u, 0u, 2.0, 5.2, 0.9f, false),
            new ListenSentence(1u, 2u, -1.0, -1.0, 0.0f, false),
        };

        var clamped = AudiobookWork.ClampSentenceEnds(input);

        Assert.Equal((1u, 0u), (clamped[0].Section, clamped[0].Sentence));
        Assert.Equal(4.5, clamped[0].End, precision: 3);
        Assert.Equal((1u, 1u), (clamped[1].Section, clamped[1].Sentence));
        Assert.Equal(9.0, clamped[1].End, precision: 3);
        Assert.Equal((1u, 2u), (clamped[2].Section, clamped[2].Sentence));
        Assert.Equal(-1.0, clamped[2].Start);
        Assert.Equal((2u, 0u), (clamped[3].Section, clamped[3].Sentence));
        Assert.Equal(12.0, clamped[3].End, precision: 3);
    }
}
