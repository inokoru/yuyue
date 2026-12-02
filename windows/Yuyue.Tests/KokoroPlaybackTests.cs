using System.Diagnostics;
using Xunit;
using Xunit.Abstractions;
using Yuyue.Core;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class KokoroPlaybackTests(ITestOutputHelper output)
{
    private sealed class InstalledKokoroFactAttribute : FactAttribute
    {
        public InstalledKokoroFactAttribute()
        {
            if (!File.Exists(Path.Combine(TestPaths.RepoRoot, "models", KokoroVoiceModel.ModelName, "model.int8.onnx")))
                Skip = "Install the Kokoro model in the repository's models directory to run this test.";
        }
    }

    [InstalledKokoroFact]
    public async Task SkippingALongSentenceReleasesTheSessionForTheNextVoiceRequest()
    {
        var root = Directory.CreateTempSubdirectory("yuyue-kokoro-step-");
        try
        {
            using var core = YuyueCore.Open(root.FullName, "kokoro-test", "windows");
            var model = new KokoroVoiceModel(core, TestPaths.RepoRoot);
            foreach (var file in KokoroVoiceModel.RawFiles)
                Assert.Equal(file.Blake3, YuyueCoreMethods.FileDigest(Path.Combine(model.ModelDir, file.Name)));
            var speaker = Assert.Single(model.GetAllSpeakers(), s => s.Id == "kokoro.zf_001");
            var engine = KokoroEngine.Instance;
            Task<byte[]?> Speak(string folder, string sentence, CancellationToken ct = default) =>
                engine.SynthesizeWavAsync(core, model, Path.Combine(root.FullName, folder), speaker, sentence, "zh", ct);

            const string longSentence = "她翻开手里的书，读到了一段熟悉的故事。窗外的风吹过树梢，阳光照进了房间。";
            Assert.NotNull(await Speak("warmup", "早上好。"));
            var timer = Stopwatch.StartNew();
            Assert.NotNull(await Speak("baseline", longSentence));
            System.TimeSpan fullRun = timer.Elapsed;
            using var skip = new CancellationTokenSource();
            var oldSentence = Speak("skipped", longSentence, skip.Token);
            await Task.Delay(50);
            Assert.False(oldSentence.IsCompleted);
            timer.Restart();
            skip.Cancel();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => oldSentence);
            System.TimeSpan drain = timer.Elapsed;
            output.WriteLine($"Full sentence {fullRun.TotalMilliseconds:F0} ms, cancellation {drain.TotalMilliseconds:F0} ms");
            Assert.True(drain < fullRun * 0.8, $"Canceled sentence held the engine for {drain} (full run {fullRun}).");
            Assert.False(Directory.Exists(Path.Combine(root.FullName, "skipped", "cache")));

            byte[] wav = Assert.IsType<byte[]>(await Speak("next", "我们读下一句。"));
            Assert.True(Aligner.TryReadWavInfo(new MemoryStream(wav), out var info));
            Assert.Equal(24_000, info.SampleRate);
            Assert.True(info.SampleCount > 0);
            Assert.Contains(wav.Skip((int)info.DataOffset), b => b != 0);
        }
        finally
        {
            KokoroEngine.Instance.CloseSession();
            try { root.Delete(recursive: true); } catch (IOException) { }
        }
    }
}
