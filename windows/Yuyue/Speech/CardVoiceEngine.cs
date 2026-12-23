using System.Text;
using Yuyue.Core;

namespace Yuyue.Speech;

/// <summary>
/// Pure helper utilities for <see cref="VoiceCard"/> text normalization, language matching,
/// and reference-clip audition playback. Cloned cards synthesize prose through configured
/// cloud cloning backends (ElevenLabs / Fish Audio zero-shot).
/// </summary>
public sealed class CardVoiceEngine : IDisposable
{
    public const int SampleRate = 24_000;

    public static CardVoiceEngine Instance { get; } = new();

    private CardVoiceEngine() { }

    public static bool SpeaksLanguage(string? tag)
    {
        if (string.IsNullOrWhiteSpace(tag)) return true;
        string t = tag.Replace('_', '-').Trim().ToLowerInvariant();
        if (t == "yue" || t.StartsWith("zh-hk") || t.StartsWith("zh-mo")) return false;
        return t == "zh" || t.StartsWith("zh-") || t == "cmn" || t == "en" || t.StartsWith("en-");
    }

    public static string PlainSpokenText(string text)
    {
        if (!text.Contains('{')) return text;
        var sb = new StringBuilder(text.Length);
        int i = 0;
        while (i < text.Length)
        {
            int a = text.IndexOf('{', i);
            if (a < 0) { sb.Append(text, i, text.Length - i); break; }
            int b = text.IndexOf('}', a + 1);
            if (b < 0) { sb.Append(text, i, text.Length - i); break; }
            sb.Append(text, i, a - i);
            string inner = text.Substring(a + 1, b - a - 1);
            int pipe = inner.IndexOf('|');
            sb.Append(pipe >= 0 ? inner[..pipe] : text.Substring(a, b - a + 1));
            i = b + 1;
        }
        return sb.ToString();
    }

    public void CloseSessions() { }

    public static string InferLanguage(string text, string fallback)
    {
        int cjk = 0, latin = 0;
        foreach (char ch in text)
        {
            if ((ch >= '\u4E00' && ch <= '\u9FFF') || (ch >= '\u3400' && ch <= '\u4DBF')) cjk++;
            else if ((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z')) latin++;
        }
        if (cjk >= 3 && cjk >= latin) return "zh";
        if (latin >= 6 && cjk == 0) return "en";
        return fallback;
    }

    /// <summary>
    /// Wraps recorded/imported reference audio samples as a playable WAV for pre-save clarity audition.
    /// </summary>
    public static byte[]? PreviewReferenceWav(float[] refSamples, int refRate)
    {
        if (refSamples.Length < 400 || refRate <= 0) return null;
        return CastScriptWorker.WrapFloatMonoAsWav(refSamples, refRate);
    }

    public void Dispose() { }
}
