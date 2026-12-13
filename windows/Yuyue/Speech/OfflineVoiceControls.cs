using System.Buffers.Binary;
using System.Globalization;
using System.IO;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.Media.Capture;
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Playback;
using Windows.Storage.Streams;
using Windows.UI;
using Windows.UI.Text;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Speech;

/// <summary>
/// Lightweight WinRT <see cref="MediaCapture"/> mono 16 kHz PCM recorder for offline voice notes,
/// Book Companion dictation, Podcast offline cut-in fallback, and foreign-language shadowing.
/// </summary>
internal sealed class OfflineMicCapture : IDisposable
{
    private MediaCapture? _capture;
    private InMemoryRandomAccessStream? _stream;
    public bool IsRecording { get; private set; }

    public async Task<bool> StartAsync()
    {
        Dispose();
        try
        {
            var capture = new MediaCapture();
            await capture.InitializeAsync(new MediaCaptureInitializationSettings
            {
                StreamingCaptureMode = StreamingCaptureMode.Audio,
            });
            var stream = new InMemoryRandomAccessStream();
            var profile = MediaEncodingProfile.CreateWav(AudioEncodingQuality.Low);
            profile.Audio.SampleRate = 16_000;
            profile.Audio.ChannelCount = 1;
            profile.Audio.BitsPerSample = 16;
            await capture.StartRecordToStreamAsync(profile, stream);
            _capture = capture;
            _stream = stream;
            IsRecording = true;
            return true;
        }
        catch
        {
            Dispose();
            return false;
        }
    }

    public async Task<(float[] Samples, int SampleRate)?> StopAsync()
    {
        var full = await StopWithWavAsync();
        return full is { } f ? (f.Samples, f.SampleRate) : null;
    }

    public async Task<(float[] Samples, int SampleRate, byte[] WavBytes)?> StopWithWavAsync()
    {
        if (!IsRecording || _capture is null || _stream is null)
        {
            Dispose();
            return null;
        }
        IsRecording = false;
        try
        {
            await _capture.StopRecordAsync();
            _stream.Seek(0);
            uint size = (uint)Math.Min(_stream.Size, 64 * 1024 * 1024UL);
            if (size <= 44) return null;

            byte[] wav = new byte[size];
            using var reader = new DataReader(_stream.GetInputStreamAt(0));
            await reader.LoadAsync(size);
            reader.ReadBytes(wav);

            var parsed = ParsePcm16Wav(wav);
            return parsed is { } p ? (p.Samples, p.SampleRate, wav) : null;
        }
        catch
        {
            return null;
        }
        finally
        {
            Dispose();
        }
    }

    private static (float[] Samples, int SampleRate)? ParsePcm16Wav(byte[] wav)
    {
        if (wav.Length < 44) return null;
        int sampleRate = 16_000;
        int dataOffset = 44;
        int dataSize = wav.Length - 44;

        int offset = 12;
        while (offset + 8 <= wav.Length)
        {
            uint chunkId = BinaryPrimitives.ReadUInt32BigEndian(wav.AsSpan(offset, 4));
            int chunkLen = BinaryPrimitives.ReadInt32LittleEndian(wav.AsSpan(offset + 4, 4));
            offset += 8;
            if (chunkLen < 0 || offset + chunkLen > wav.Length) break;

            // "fmt " = 0x666D7420
            if (chunkId == 0x666D7420 && chunkLen >= 16)
            {
                sampleRate = BinaryPrimitives.ReadInt32LittleEndian(wav.AsSpan(offset + 4, 4));
            }
            // "data" = 0x64617461
            else if (chunkId == 0x64617461)
            {
                dataOffset = offset;
                dataSize = chunkLen;
                break;
            }
            offset += chunkLen + (chunkLen & 1);
        }

        int count = dataSize / 2;
        if (count <= 0) return null;
        float[] samples = new float[count];
        for (int i = 0; i < count; i++)
        {
            short s = BinaryPrimitives.ReadInt16LittleEndian(wav.AsSpan(dataOffset + i * 2, 2));
            samples[i] = s / 32768f;
        }
        return (samples, sampleRate > 0 ? sampleRate : 16_000);
    }

    public void Dispose()
    {
        IsRecording = false;
        try { _capture?.Dispose(); } catch { }
        _capture = null;
        try { _stream?.Dispose(); } catch { }
        _stream = null;
    }
}

/// <summary>
/// Shared WinUI builders for offline Clean-mode voice dictation (Thought editor &amp; Book Companion)
/// and Verbatim 10ms-timestamp Shadowing Coach evaluation.
/// </summary>
public static class OfflineVoiceControls
{
    /// <summary>Central entry-point switch for the oral shadowing UI (temporarily hidden).</summary>
    public const bool ShadowingFeatureEnabled = false;

    public static Button CreateMicButton(
        LibraryService? library,
        string language,
        bool dark,
        Action<string> onInsert,
        int size = 28)
    {
        var p = ThemeHelper.Palette(dark);
        var micCapture = new OfflineMicCapture();
        bool busy = false;
        bool disposed = false;
        DateTime recStartedUtc = DateTime.UtcNow;
        var maxRecTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(500) };

        var btn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Width = size,
            MinWidth = size,
            Height = size,
            MinHeight = size,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            VerticalAlignment = VerticalAlignment.Center,
            Content = YYIcons.Make("mic", 13, ThemeHelper.Brush(p.T2)),
        };
        ToolTipService.SetToolTip(btn, L10n.T("离线语音输入（自动去除口头禅）"));
        AutomationProperties.SetName(btn, L10n.T("语音输入"));

        void RefreshVisual(string? tip = null)
        {
            if (disposed) return;
            if (busy)
            {
                btn.IsEnabled = false;
                btn.Background = new SolidColorBrush(Colors.Transparent);
                btn.Content = new ProgressRing { Width = 14, Height = 14, IsActive = true };
            }
            else if (micCapture.IsRecording)
            {
                btn.IsEnabled = true;
                btn.Background = ThemeHelper.Brush(p.Danger);
                btn.Content = new Border
                {
                    Width = 9,
                    Height = 9,
                    CornerRadius = new CornerRadius(2),
                    Background = ThemeHelper.Brush(Colors.White),
                };
            }
            else
            {
                btn.IsEnabled = true;
                btn.Background = new SolidColorBrush(Colors.Transparent);
                btn.Content = YYIcons.Make("mic", 13, ThemeHelper.Brush(p.T2));
            }
            if (!string.IsNullOrWhiteSpace(tip))
                ToolTipService.SetToolTip(btn, tip);
        }

        async Task StopAndTranscribeCohereAsync(LibraryService lib, string normLang)
        {
            maxRecTimer.Stop();
            busy = true;
            RefreshVisual(L10n.T("正在离线整理语音…"));
            try
            {
                var captured = await micCapture.StopAsync();
                if (disposed) return;
                if (captured is { } cap && cap.Samples.Length > 0)
                {
                    string? text = await CohereListener.TranscribeBufferTextAsync(
                        lib.DataDir,
                        cap.Samples,
                        cap.SampleRate,
                        normLang,
                        AsrTranscriptStyle.Clean);
                    if (disposed) return;
                    if (!string.IsNullOrWhiteSpace(text))
                    {
                        onInsert(text.Trim());
                        RefreshVisual(L10n.T("离线语音输入（自动去除口头禅）"));
                    }
                    else
                    {
                        RefreshVisual(L10n.T("未识别到清晰人声，请重试"));
                    }
                }
                else
                {
                    RefreshVisual(L10n.T("未录到声音，请重试"));
                }
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                RefreshVisual(UserErrorFormatter.Format(ex, "语音识别失败，请重试"));
            }
            finally
            {
                busy = false;
                RefreshVisual();
            }
        }

        LibraryService? activeCohereLib = null;
        string activeCohereLang = "auto";
        maxRecTimer.Tick += (_, _) =>
        {
            if (disposed || busy || !micCapture.IsRecording)
            {
                maxRecTimer.Stop();
                return;
            }
            if ((DateTime.UtcNow - recStartedUtc).TotalSeconds >= 45.0 && activeCohereLib is { } libNow)
            {
                maxRecTimer.Stop();
                _ = StopAndTranscribeCohereAsync(libNow, activeCohereLang);
            }
        };

        btn.Unloaded += (_, _) =>
        {
            disposed = true;
            maxRecTimer.Stop();
            micCapture.Dispose();
        };

        btn.Click += async (_, _) =>
        {
            if (busy || disposed) return;
            try
            {
                var lib = library ?? App.CurrentApp?.Library;
                string normLang = CohereListener.NormalizeRequestLanguage(language);

                // If Cohere is ready locally, use offline MediaCapture + Clean mode; otherwise fall back to WinRT SpeechRecognizer.
                if (lib is not null && CohereListener.ShouldUse(lib, normLang))
                {
                    if (!micCapture.IsRecording)
                    {
                        bool ok = await micCapture.StartAsync();
                        if (disposed) return;
                        if (ok)
                        {
                            activeCohereLib = lib;
                            activeCohereLang = normLang;
                            recStartedUtc = DateTime.UtcNow;
                            maxRecTimer.Start();
                        }
                        RefreshVisual(ok ? L10n.T("再次点击停止并转为文字") : L10n.T("无法打开麦克风"));
                        return;
                    }

                    await StopAndTranscribeCohereAsync(lib, normLang);
                }
                else
                {
                    busy = true;
                    RefreshVisual(L10n.T("正在聆听…"));
                    try
                    {
                        using var cts = new CancellationTokenSource(System.TimeSpan.FromSeconds(15));
                        var (text, err) = await WindowsTranscriber.RecognizeMicrophoneOnceAsync(
                            string.IsNullOrWhiteSpace(language) || language == "auto" ? "zh-CN" : language,
                            cts.Token);
                        if (disposed) return;
                        if (!string.IsNullOrWhiteSpace(text))
                        {
                            onInsert(text.Trim());
                            RefreshVisual(L10n.T("语音输入"));
                        }
                        else
                        {
                            RefreshVisual(err ?? L10n.T("未识别到清晰人声，请重试"));
                        }
                    }
                    catch (OperationCanceledException)
                    {
                    }
                    catch (Exception ex)
                    {
                        RefreshVisual(UserErrorFormatter.Format(ex, "语音识别失败，请重试"));
                    }
                    finally
                    {
                        busy = false;
                        RefreshVisual();
                    }
                }
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                busy = false;
                RefreshVisual(UserErrorFormatter.Format(ex, "语音识别失败，请重试"));
            }
        };

        return btn;
    }

    public static async Task<ShadowingReport?> EvaluateRecordedShadowingAsync(
        LibraryService library,
        float[] samples,
        int sampleRate,
        string referenceText,
        string language,
        double? referenceDurationSec,
        CancellationToken ct = default)
    {
        if (samples.Length == 0 || sampleRate <= 0) return null;
        string normLang = ShadowingTextSplitter.EffectiveLanguage(language, referenceText);
        HeardWord[]? heard = null;

        if (CohereListener.ShouldUse(library, normLang))
        {
            var res = await CohereListener.TranscribeBufferDetailedAsync(
                library.DataDir,
                samples,
                sampleRate,
                normLang,
                AsrTranscriptStyle.Verbatim,
                wordTimestamps: true,
                vadSplit: false,
                ct: ct);
            heard = res?.Words;
        }

        if (heard is null || heard.Length == 0)
        {
            // Fallback to SenseVoice if installed
            if (SenseVoiceListener.IsInstalled(library.DataDir))
            {
                heard = await Task.Run(() => SenseVoiceListener.TranscribeSamples(
                    library.DataDir,
                    samples,
                    sampleRate,
                    normLang == "auto" ? "en" : normLang,
                    punctuated: false,
                    offsetSec: 0.0), ct);
            }
        }

        if (heard is null || heard.Length == 0)
            return null;

        return await Task.Run(() => YuyueCoreMethods.EvaluateShadowing(
            referenceText,
            heard,
            normLang,
            referenceDurationSec is > 0.2 ? referenceDurationSec : null), ct);
    }

    public static (Grid Overlay, Action Dispose) CreateShadowingPracticeOverlay(
        ShadowingPracticeRequest request,
        bool dark,
        Action onClose)
    {
        var pal = ShadowingPalette.For(dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        var latinSerif = new FontFamily(YYFontFamily.LatinSerif.WindowsFamily());
        var mono = new FontFamily("Consolas, Cascadia Mono, Courier New");
        double[] speeds = [1.0, 0.75, 0.9];

        ShadowingPracticeMode baseMode = request.Mode;
        var items = new List<ShadowingPracticeItem>(request.Items);
        string fullText = request.FullText;
        int currentIndex = items.Count > 0 ? Math.Clamp(request.InitialIndex, 0, items.Count - 1) : 0;
        bool paraWhole = false;
        ShadowingDrillState? drill = null;
        ShadowingWordInfo? wordInfo = request.InitialWordInfo;
        bool wordSaved = false;

        double speed = 1.0;
        bool blindListen = false;
        bool peekRevealed = false;
        bool recording = false;
        bool analyzing = false;
        bool playingOriginal = false;
        bool playingMine = false;
        DateTime recordStartedUtc = DateTime.UtcNow;
        Guid attemptToken = Guid.NewGuid();
        string? errorHint = null;
        bool disposed = false;

        var reports = new Dictionary<string, ShadowingReport>(StringComparer.Ordinal);
        ShadowingReport? drillReport = null;
        string? lastWavPath = null;
        string? drillWavPath = null;
        OfflineMicCapture? micCapture = null;
        MediaPlayer? clipPlayer = null;
        var recTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(200) };

        if (baseMode == ShadowingPracticeMode.Word && items.Count > 0)
        {
            string w = items[0].Text;
            wordInfo ??= request.OnLookupWord?.Invoke(w);
            wordSaved = request.IsWordSaved?.Invoke(w) ?? false;
        }

        bool IsWordView() => drill is not null || baseMode == ShadowingPracticeMode.Word;
        bool CanStep() => drill is null && baseMode switch
        {
            ShadowingPracticeMode.Stream => items.Count > 1,
            ShadowingPracticeMode.Para => !paraWhole && items.Count > 1,
            _ => false,
        };
        ShadowingPracticeItem ActiveItem()
        {
            if (drill is not null)
                return new ShadowingPracticeItem($"drill-{drill.Word}", drill.Word);
            if (baseMode == ShadowingPracticeMode.Para && paraWhole)
                return new ShadowingPracticeItem("para-whole", fullText);
            if (items.Count == 0)
                return new ShadowingPracticeItem("empty", fullText);
            return items[Math.Clamp(currentIndex, 0, items.Count - 1)];
        }
        ShadowingReport? ActiveReport() => drill is not null ? drillReport : (reports.TryGetValue(ActiveItem().Id, out var r) ? r : null);
        string? ActiveWavPath() => drill is not null ? drillWavPath : lastWavPath;
        ShadowingWordInfo? ActiveWordInfo() => drill?.Info ?? wordInfo;
        bool ActiveWordSaved() => drill?.Saved ?? wordSaved;

        static void TryDeleteFile(ref string? path)
        {
            if (string.IsNullOrEmpty(path)) return;
            try { if (File.Exists(path)) File.Delete(path); } catch { }
            path = null;
        }

        static string? WriteTempWav(byte[] wavBytes)
        {
            try
            {
                string path = Path.Combine(Path.GetTempPath(), $"yy-shadow-{Guid.NewGuid():N}.wav");
                File.WriteAllBytes(path, wavBytes);
                return path;
            }
            catch
            {
                return null;
            }
        }

        void StopOriginal()
        {
            playingOriginal = false;
            try { request.OnStopOriginal(); } catch { }
        }

        void StopMine()
        {
            playingMine = false;
            if (clipPlayer is not null)
            {
                try { clipPlayer.Pause(); clipPlayer.Dispose(); } catch { }
                clipPlayer = null;
            }
        }

        void StopAllActive()
        {
            attemptToken = Guid.NewGuid();
            analyzing = false;
            recording = false;
            recTimer.Stop();
            StopOriginal();
            StopMine();
            if (micCapture is not null)
            {
                try { micCapture.Dispose(); } catch { }
                micCapture = null;
            }
        }

        void DisposeAll()
        {
            if (disposed) return;
            disposed = true;
            StopAllActive();
            TryDeleteFile(ref lastWavPath);
            TryDeleteFile(ref drillWavPath);
        }

        void RequestClose()
        {
            DisposeAll();
            onClose();
        }

        var overlay = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            Background = ThemeHelper.Brush(pal.Scrim),
        };
        overlay.PointerPressed += (s, e) =>
        {
            if (ReferenceEquals(e.OriginalSource, overlay))
                RequestClose();
        };

        var card = new Border
        {
            Width = IsWordView() ? 416 : 486,
            Height = IsWordView() ? 404 : 520,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            CornerRadius = new CornerRadius(20),
            Background = ThemeHelper.Brush(pal.Surface),
            BorderBrush = ThemeHelper.Brush(pal.Hairline),
            BorderThickness = new Thickness(0.75),
            Margin = new Thickness(24),
        };
        ThemeHelper.ApplyElevation(card, overlay, 24f);
        overlay.Children.Add(card);
        overlay.Unloaded += (_, _) => DisposeAll();

        var recClockText = new TextBlock
        {
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(pal.Secondary),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Action rebuild = () => { };
        recTimer.Tick += (_, _) =>
        {
            if (!recording || disposed) return;
            var elapsed = DateTime.UtcNow - recordStartedUtc;
            if (elapsed.TotalSeconds >= 45.0)
            {
                recTimer.Stop();
                _ = ToggleRecordAsync();
                return;
            }
            recClockText.Text = string.Format(
                CultureInfo.InvariantCulture,
                "{0} · {1:00}:{2:00}",
                L10n.T("正在收音"),
                (int)elapsed.TotalMinutes,
                elapsed.Seconds);
        };

        Button MakeFlatButton(object content, double height, Thickness pad, Color bg, Color border, double borderThickness, double radius, Action onClick)
        {
            var b = new Button
            {
                Content = content,
                Height = height,
                MinHeight = height,
                MinWidth = 0,
                Padding = pad,
                CornerRadius = new CornerRadius(radius),
                Background = ThemeHelper.Brush(bg),
                BorderBrush = ThemeHelper.Brush(border),
                BorderThickness = new Thickness(borderThickness),
                UseSystemFocusVisuals = false,
                VerticalAlignment = VerticalAlignment.Center,
            };
            b.Click += (_, _) => onClick();
            return b;
        }

        Button MakeChip(string iconName, string label, bool highlighted, bool compact, Action onClick)
        {
            var fg = ThemeHelper.Brush(highlighted ? pal.Ok : pal.Ink);
            var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(YYIcons.Make(iconName, compact ? 10 : 11, fg));
            sp.Children.Add(L10n.Skip(new TextBlock
            {
                Text = label,
                FontSize = compact ? 11 : 12,
                FontWeight = FontWeights.Medium,
                Foreground = fg,
                VerticalAlignment = VerticalAlignment.Center,
            }));
            return MakeFlatButton(
                sp,
                height: compact ? 25 : 30,
                pad: compact ? new Thickness(9, 0, 9, 0) : new Thickness(11, 0, 11, 0),
                bg: highlighted ? pal.OkSoft : pal.ChipBg,
                border: highlighted ? pal.OkEdge : pal.Hairline,
                borderThickness: 0.65,
                radius: 15,
                onClick: onClick);
        }

        void PlayOriginalAt(double rate)
        {
            if (recording || disposed) return;
            StopMine();
            StopOriginal();
            errorHint = null;
            var tok = Guid.NewGuid();
            attemptToken = tok;
            playingOriginal = true;
            var itemNow = ActiveItem();
            bool inDrill = drill is not null;
            var dq = overlay.DispatcherQueue;
            rebuild();
            request.OnPlayOriginal(itemNow, rate, inDrill, () =>
            {
                void Done()
                {
                    if (disposed || attemptToken != tok) return;
                    playingOriginal = false;
                    rebuild();
                }
                if (dq is not null) dq.TryEnqueue(Done);
                else Done();
            });
        }

        void TogglePlayMine()
        {
            if (playingMine)
            {
                StopMine();
                rebuild();
                return;
            }
            string? path = ActiveWavPath();
            if (string.IsNullOrEmpty(path) || !File.Exists(path) || recording || disposed) return;
            StopOriginal();
            try
            {
                var mp = new MediaPlayer();
                var dq = overlay.DispatcherQueue;
                mp.MediaEnded += (_, _) =>
                {
                    dq?.TryEnqueue(() =>
                    {
                        if (!ReferenceEquals(clipPlayer, mp)) return;
                        StopMine();
                        if (!disposed) rebuild();
                    });
                };
                mp.Source = MediaSource.CreateFromUri(new Uri(path));
                clipPlayer = mp;
                playingMine = true;
                mp.Play();
                rebuild();
            }
            catch
            {
                StopMine();
                rebuild();
            }
        }

        void JumpTo(int idx)
        {
            StopAllActive();
            TryDeleteFile(ref lastWavPath);
            errorHint = null;
            peekRevealed = false;
            currentIndex = items.Count > 0 ? Math.Clamp(idx, 0, items.Count - 1) : 0;
            rebuild();
        }

        void EnterDrill(string rawWord)
        {
            string clean = ShadowingTextSplitter.CleanLookupToken(rawWord);
            if (string.IsNullOrEmpty(clean)) return;
            StopAllActive();
            TryDeleteFile(ref drillWavPath);
            drillReport = null;
            errorHint = null;
            var info = request.OnLookupWord?.Invoke(clean);
            bool saved = request.IsWordSaved?.Invoke(clean) ?? false;
            drill = new ShadowingDrillState(clean, info, saved);
            rebuild();
        }

        void ExitDrill()
        {
            StopAllActive();
            TryDeleteFile(ref drillWavPath);
            drillReport = null;
            errorHint = null;
            drill = null;
            rebuild();
        }

        async Task ToggleRecordAsync()
        {
            if (analyzing || disposed) return;
            if (!recording)
            {
                StopOriginal();
                StopMine();
                errorHint = null;
                attemptToken = Guid.NewGuid();
                var cap = new OfflineMicCapture();
                bool started = false;
                try
                {
                    started = await cap.StartAsync();
                }
                catch (OperationCanceledException)
                {
                    cap.Dispose();
                    return;
                }
                catch (Exception ex)
                {
                    cap.Dispose();
                    if (!disposed)
                    {
                        errorHint = UserErrorFormatter.Format(ex, "无法打开麦克风，请检查系统麦克风权限");
                        rebuild();
                    }
                    return;
                }
                if (!started)
                {
                    cap.Dispose();
                    if (!disposed)
                    {
                        errorHint = L10n.T("无法打开麦克风，请检查系统麦克风权限");
                        rebuild();
                    }
                    return;
                }
                if (disposed)
                {
                    cap.Dispose();
                    return;
                }
                micCapture = cap;
                recording = true;
                recordStartedUtc = DateTime.UtcNow;
                recClockText.Text = $"{L10n.T("正在收音")} · 00:00";
                recTimer.Start();
                rebuild();
                return;
            }

            var active = micCapture;
            micCapture = null;
            recording = false;
            recTimer.Stop();
            double elapsedSec = (DateTime.UtcNow - recordStartedUtc).TotalSeconds;
            bool inDrill = drill is not null;
            bool isWord = IsWordView();
            var tok = attemptToken;
            var itemNow = ActiveItem();
            string lang = ShadowingTextSplitter.EffectiveLanguage(request.Language, itemNow.Text);
            analyzing = true;
            rebuild();

            try
            {
                var captured = active is not null ? await active.StopWithWavAsync() : null;
                if (disposed || attemptToken != tok) return;
                if (captured is null || captured.Value.Samples.Length == 0 || elapsedSec < (isWord ? 0.18 : 0.25))
                {
                    errorHint = L10n.T("录音太短，请完整跟读后再试");
                    return;
                }
                string? savedWav = WriteTempWav(captured.Value.WavBytes);
                if (savedWav is not null)
                {
                    if (inDrill)
                    {
                        TryDeleteFile(ref drillWavPath);
                        drillWavPath = savedWav;
                    }
                    else
                    {
                        TryDeleteFile(ref lastWavPath);
                        lastWavPath = savedWav;
                    }
                }
                var report = await EvaluateRecordedShadowingAsync(
                    request.Library,
                    captured.Value.Samples,
                    captured.Value.SampleRate,
                    itemNow.Text,
                    lang,
                    !isWord && itemNow.DurationSec is > 0.2 ? itemNow.DurationSec : null);
                if (disposed || attemptToken != tok) return;
                if (report is null)
                {
                    errorHint = isWord
                        ? L10n.T("未识别到清晰发音，请重试")
                        : L10n.T("未识别到清晰跟读，请先下载离线语音识别模型或重试");
                }
                else
                {
                    errorHint = null;
                    if (inDrill) drillReport = report;
                    else reports[itemNow.Id] = report;
                }
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                if (!disposed && attemptToken == tok)
                {
                    errorHint = UserErrorFormatter.Format(ex, "跟读评测失败，请重试");
                }
            }
            finally
            {
                active?.Dispose();
                if (!disposed && attemptToken == tok)
                {
                    analyzing = false;
                    rebuild();
                }
            }
        }

        rebuild = () =>
        {
            if (disposed) return;
            bool wordView = IsWordView();
            bool canStepNow = CanStep();
            var item = ActiveItem();
            var report = ActiveReport();
            string effLang = ShadowingTextSplitter.EffectiveLanguage(request.Language, item.Text);

            card.Width = wordView ? 416 : 486;
            card.Height = wordView ? 404 : 520;

            var root = new Grid();
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            // Top header + optional paragraph sub-strip
            var topStack = new StackPanel { Spacing = 0 };
            var header = new Grid { Padding = new Thickness(18, 13, 18, 12), ColumnSpacing = 8 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var headerLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            if (drill is not null)
            {
                var backSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
                backSp.Children.Add(YYIcons.Make("chevron-left", 11, ThemeHelper.Brush(pal.Secondary)));
                backSp.Children.Add(L10n.Skip(new TextBlock { Text = L10n.T("返回句中"), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(pal.Secondary) }));
                headerLeft.Children.Add(MakeFlatButton(backSp, 27, new Thickness(9, 0, 9, 0), pal.Inset, Colors.Transparent, 0, 14, ExitDrill));
                headerLeft.Children.Add(L10n.Skip(new TextBlock { Text = L10n.T("单词精练"), FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(pal.Ink), VerticalAlignment = VerticalAlignment.Center }));
            }
            else
            {
                string title = baseMode switch
                {
                    ShadowingPracticeMode.Word => L10n.T("单词跟读"),
                    ShadowingPracticeMode.Phrase or ShadowingPracticeMode.Para => L10n.T("选段跟读"),
                    _ => $"{L10n.T("跟读")} · {currentIndex + 1} / {Math.Max(1, items.Count)}",
                };
                headerLeft.Children.Add(L10n.Skip(new TextBlock { Text = title, FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(pal.Ink), VerticalAlignment = VerticalAlignment.Center }));
                string? tag = baseMode switch
                {
                    ShadowingPracticeMode.Phrase => L10n.T("片段"),
                    ShadowingPracticeMode.Para => $"{items.Count} {L10n.T("句")}",
                    _ => null,
                };
                if (tag is not null)
                {
                    headerLeft.Children.Add(new Border
                    {
                        Background = ThemeHelper.Brush(pal.Inset),
                        CornerRadius = new CornerRadius(10),
                        Padding = new Thickness(7, 2, 7, 2),
                        VerticalAlignment = VerticalAlignment.Center,
                        Child = L10n.Skip(new TextBlock { Text = tag, FontSize = 10.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(pal.Secondary) }),
                    });
                }
                if (baseMode == ShadowingPracticeMode.Stream && !string.IsNullOrWhiteSpace(item.Subtitle))
                {
                    headerLeft.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = item.Subtitle,
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(pal.Muted),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                    }));
                }
            }
            Grid.SetColumn(headerLeft, 0);
            header.Children.Add(headerLeft);

            var headerRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            string rateText = Math.Abs(speed - 0.75) < 0.01 ? "0.75×" : speed.ToString("0.0×", CultureInfo.InvariantCulture);
            headerRight.Children.Add(MakeFlatButton(
                L10n.Skip(new TextBlock
                {
                    Text = rateText,
                    FontSize = 11.5,
                    FontWeight = speed < 0.99 ? FontWeights.SemiBold : FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(speed < 0.99 ? pal.Ink : pal.Secondary),
                }),
                height: 27,
                pad: new Thickness(9, 0, 9, 0),
                bg: speed < 0.99 ? pal.Inset : Colors.Transparent,
                border: pal.Hairline,
                borderThickness: 0.75,
                radius: 14,
                onClick: () =>
                {
                    int idx = Array.FindIndex(speeds, s => Math.Abs(s - speed) < 0.02);
                    speed = speeds[(Math.Max(0, idx) + 1) % speeds.Length];
                    rebuild();
                }));

            if (!wordView)
            {
                headerRight.Children.Add(MakeFlatButton(
                    L10n.Skip(new TextBlock
                    {
                        Text = blindListen ? L10n.T("显文") : L10n.T("盲听"),
                        FontSize = 11.5,
                        FontWeight = blindListen ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(blindListen ? pal.Ink : pal.Secondary),
                    }),
                    height: 27,
                    pad: new Thickness(9, 0, 9, 0),
                    bg: blindListen ? pal.Inset : Colors.Transparent,
                    border: pal.Hairline,
                    borderThickness: 0.75,
                    radius: 14,
                    onClick: () =>
                    {
                        blindListen = !blindListen;
                        peekRevealed = false;
                        rebuild();
                    }));
            }

            var closeBtn = MakeFlatButton(
                YYIcons.Make("xmark", 10.5, ThemeHelper.Brush(pal.Secondary)),
                height: 27,
                pad: new Thickness(0),
                bg: pal.Inset,
                border: Colors.Transparent,
                borderThickness: 0,
                radius: 14,
                onClick: RequestClose);
            closeBtn.Width = 27;
            AutomationProperties.SetName(closeBtn, L10n.T("关闭跟读"));
            headerRight.Children.Add(closeBtn);
            Grid.SetColumn(headerRight, 1);
            header.Children.Add(headerRight);
            topStack.Children.Add(header);

            if (baseMode == ShadowingPracticeMode.Para && drill is null && items.Count > 1)
            {
                var paraStack = new StackPanel { Spacing = 8, Padding = new Thickness(18, 0, 18, 10) };
                var segRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
                segRow.Children.Add(MakeFlatButton(
                    L10n.Skip(new TextBlock
                    {
                        Text = $"{L10n.T("逐句练")} ({currentIndex + 1}/{items.Count})",
                        FontSize = 11.5,
                        FontWeight = !paraWhole ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(!paraWhole ? pal.Ink : pal.Secondary),
                    }),
                    25, new Thickness(11, 0, 11, 0), !paraWhole ? pal.Surface : Colors.Transparent, Colors.Transparent, 0, 13,
                    () => { if (paraWhole) { StopAllActive(); paraWhole = false; rebuild(); } }));
                segRow.Children.Add(MakeFlatButton(
                    L10n.Skip(new TextBlock
                    {
                        Text = L10n.T("整段连读"),
                        FontSize = 11.5,
                        FontWeight = paraWhole ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(paraWhole ? pal.Ink : pal.Secondary),
                    }),
                    25, new Thickness(11, 0, 11, 0), paraWhole ? pal.Surface : Colors.Transparent, Colors.Transparent, 0, 13,
                    () => { if (!paraWhole) { StopAllActive(); paraWhole = true; rebuild(); } }));
                paraStack.Children.Add(new Border
                {
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Background = ThemeHelper.Brush(pal.Inset),
                    CornerRadius = new CornerRadius(15),
                    Padding = new Thickness(2.5),
                    Child = segRow,
                });

                if (!paraWhole)
                {
                    var pips = new Grid { ColumnSpacing = 4 };
                    for (int i = 0; i < items.Count; i++)
                    {
                        int captured = i;
                        pips.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        Color pipColor = i == currentIndex
                            ? pal.Ink
                            : reports.TryGetValue(items[i].Id, out var rep)
                                ? (rep.AccuracyPct >= 80 ? pal.Ok : (rep.AccuracyPct >= 60 ? pal.Warn : pal.Coral))
                                : pal.Hairline;
                        var pipBtn = new Button
                        {
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            Height = 12,
                            MinHeight = 12,
                            MinWidth = 0,
                            Padding = new Thickness(0, 4, 0, 4),
                            Background = new SolidColorBrush(Colors.Transparent),
                            BorderThickness = new Thickness(0),
                            UseSystemFocusVisuals = false,
                            Content = new Border { Height = 3.5, CornerRadius = new CornerRadius(2), Background = ThemeHelper.Brush(pipColor) },
                        };
                        pipBtn.Click += (_, _) => { if (captured != currentIndex) JumpTo(captured); };
                        Grid.SetColumn(pipBtn, i);
                        pips.Children.Add(pipBtn);
                    }
                    paraStack.Children.Add(pips);
                }
                topStack.Children.Add(paraStack);
            }

            topStack.Children.Add(new Border { Height = 0.75, Background = ThemeHelper.Brush(pal.Hairline) });
            Grid.SetRow(topStack, 0);
            root.Children.Add(topStack);

            // Scrollable practice canvas
            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            };

            if (wordView)
            {
                string word = item.Text;
                bool isCjk = ShadowingTextSplitter.ContainsCjk(word);
                bool? matched = report is null
                    ? null
                    : (report.AccuracyPct >= 95 || (report.Tokens.Length == 1 && report.Tokens[0].Kind == ShadowTokenKind.Matched));
                var wStack = new StackPanel
                {
                    Spacing = 10,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Padding = new Thickness(24, 28, 24, 20),
                };
                var wordBtn = MakeFlatButton(
                    L10n.Skip(new TextBlock
                    {
                        Text = word,
                        FontFamily = isCjk ? serif : latinSerif,
                        FontSize = isCjk ? 40 : (word.Length > 16 ? 28 : 36),
                        Foreground = ThemeHelper.Brush(matched == true ? pal.Ok : pal.Ink),
                        TextAlignment = TextAlignment.Center,
                        TextWrapping = TextWrapping.Wrap,
                    }),
                    double.NaN, new Thickness(8, 2, 8, 2), Colors.Transparent, Colors.Transparent, 0, 10,
                    () => PlayOriginalAt(speed));
                wordBtn.HorizontalAlignment = HorizontalAlignment.Center;
                wordBtn.IsEnabled = !recording;
                wStack.Children.Add(wordBtn);

                var info = ActiveWordInfo();
                if (!string.IsNullOrWhiteSpace(info?.Phonetic))
                {
                    wStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = info.Phonetic,
                        FontFamily = mono,
                        FontSize = 13.5,
                        Foreground = ThemeHelper.Brush(pal.Muted),
                        HorizontalAlignment = HorizontalAlignment.Center,
                    }));
                }
                if (!string.IsNullOrWhiteSpace(info?.Meaning))
                {
                    wStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = info.Meaning,
                        FontSize = 13,
                        Foreground = ThemeHelper.Brush(pal.Secondary),
                        TextAlignment = TextAlignment.Center,
                        TextWrapping = TextWrapping.Wrap,
                        MaxLines = 3,
                        MaxWidth = 320,
                        HorizontalAlignment = HorizontalAlignment.Center,
                    }));
                }
                if (report is not null && matched is bool isMatch)
                {
                    string? heard = report.Tokens.Select(t => t.Heard?.Trim()).FirstOrDefault(h => !string.IsNullOrEmpty(h));
                    string verdict = isMatch
                        ? L10n.T("读准了")
                        : heard is not null
                            ? $"{L10n.T("听起来像")}「{heard}」，{L10n.T("再试一次")}"
                            : L10n.T("未识别到清晰发音，再试一次");
                    var vp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                    vp.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), Background = ThemeHelper.Brush(isMatch ? pal.Ok : pal.Coral) });
                    vp.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = verdict,
                        FontSize = 12.5,
                        FontWeight = isMatch ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(isMatch ? pal.Ok : pal.Coral),
                    }));
                    wStack.Children.Add(new Border
                    {
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(0, 4, 0, 0),
                        Padding = new Thickness(12, 6, 12, 6),
                        CornerRadius = new CornerRadius(15),
                        Background = ThemeHelper.Brush(isMatch ? pal.OkSoft : pal.CoralSoft),
                        BorderBrush = ThemeHelper.Brush(isMatch ? pal.OkEdge : pal.CoralEdge),
                        BorderThickness = new Thickness(0.5),
                        Child = vp,
                    });
                }

                var chips = new ShadowingWrapPanel { HorizontalSpacing = 8, VerticalSpacing = 8, Centered = true, Margin = new Thickness(0, 6, 0, 0) };
                if (!string.IsNullOrEmpty(ActiveWavPath()))
                {
                    chips.Children.Add(MakeChip(playingMine ? "stop" : "play", playingMine ? L10n.T("停止回听") : L10n.T("回听我的"), false, false, TogglePlayMine));
                }
                if (matched == false)
                {
                    chips.Children.Add(MakeChip("speaker", L10n.T("0.75× 慢读"), false, false, () =>
                    {
                        speed = 0.75;
                        PlayOriginalAt(0.75);
                    }));
                }
                if (request.OnToggleVocab is not null && !string.IsNullOrEmpty(ShadowingTextSplitter.CleanLookupToken(word)))
                {
                    bool savedNow = ActiveWordSaved();
                    chips.Children.Add(MakeChip(savedNow ? "checkmark" : "plus", savedNow ? L10n.T("已收生词本") : L10n.T("生词本"), savedNow, false, () =>
                    {
                        string? ctx = drill is not null
                            ? (baseMode == ShadowingPracticeMode.Para && paraWhole ? fullText : (currentIndex < items.Count ? items[currentIndex].Text : null))
                            : request.ContextSentence;
                        bool next = request.OnToggleVocab(word, ActiveWordInfo(), ctx, !savedNow);
                        if (drill is not null) drill = new ShadowingDrillState(drill.Word, drill.Info, next);
                        else wordSaved = next;
                        rebuild();
                    }));
                }
                if (drill is null && !string.IsNullOrWhiteSpace(request.ContextSentence))
                {
                    string ctx = request.ContextSentence;
                    chips.Children.Add(MakeChip("chevron-right", L10n.T("在原句中练"), false, false, () =>
                    {
                        StopAllActive();
                        baseMode = ShadowingPracticeMode.Phrase;
                        items = [new ShadowingPracticeItem("ctx-0", ctx)];
                        fullText = ctx;
                        currentIndex = 0;
                        TryDeleteFile(ref lastWavPath);
                        errorHint = null;
                        rebuild();
                    }));
                }
                if (chips.Children.Count > 0) wStack.Children.Add(chips);
                var centerHost = new Grid { MinHeight = 230 };
                centerHost.Children.Add(wStack);
                scroll.Content = centerHost;
            }
            else
            {
                string text = item.Text;
                bool dense = (baseMode == ShadowingPracticeMode.Para && paraWhole) || text.Length > 140;
                bool isUnspaced = ShadowingTextSplitter.IsUnspacedLanguage(effLang, text);
                var pStack = new StackPanel { Spacing = 14, Padding = new Thickness(22, 22, 22, 18) };

                if (blindListen && !peekRevealed && report is null)
                {
                    var veil = new StackPanel
                    {
                        Spacing = 12,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                    };
                    veil.Children.Add(YYIcons.Make("eye", 20, ThemeHelper.Brush(pal.Muted)));
                    veil.Children.Add(L10n.Skip(new TextBlock { Text = L10n.T("盲听中 · 先听原句再开口跟读"), FontSize = 13, Foreground = ThemeHelper.Brush(pal.Secondary) }));
                    var peekBtn = MakeChip("eye", L10n.T("偷看原文"), false, false, () => { peekRevealed = true; rebuild(); });
                    peekBtn.HorizontalAlignment = HorizontalAlignment.Center;
                    veil.Children.Add(peekBtn);
                    pStack.Children.Add(new Border
                    {
                        MinHeight = 148,
                        Padding = new Thickness(20),
                        CornerRadius = new CornerRadius(14),
                        Background = ThemeHelper.Brush(pal.ChipBg),
                        BorderBrush = ThemeHelper.Brush(pal.Hairline),
                        BorderThickness = new Thickness(0.5),
                        Child = veil,
                    });
                }
                else if (report is not null)
                {
                    if (isUnspaced)
                    {
                        var tb = new TextBlock
                        {
                            FontFamily = serif,
                            FontSize = dense ? 17.5 : 21,
                            LineHeight = dense ? 29 : 34,
                            TextWrapping = TextWrapping.Wrap,
                        };
                        foreach (var tok in report.Tokens)
                        {
                            switch (tok.Kind)
                            {
                                case ShadowTokenKind.Matched:
                                    tb.Inlines.Add(new Run { Text = tok.Expected, Foreground = ThemeHelper.Brush(pal.Ok) });
                                    break;
                                case ShadowTokenKind.Missed:
                                    tb.Inlines.Add(new Run { Text = tok.Expected, Foreground = ThemeHelper.Brush(pal.Coral), TextDecorations = TextDecorations.Strikethrough });
                                    break;
                                case ShadowTokenKind.Substituted:
                                    tb.Inlines.Add(new Run { Text = tok.Expected, Foreground = ThemeHelper.Brush(pal.Coral), TextDecorations = TextDecorations.Underline });
                                    if (!string.IsNullOrWhiteSpace(tok.Heard))
                                        tb.Inlines.Add(new Run { Text = $"({tok.Heard})", FontSize = 12, Foreground = ThemeHelper.Brush(pal.Muted) });
                                    break;
                            }
                        }
                        pStack.Children.Add(tb);
                    }
                    else
                    {
                        double fs = dense ? 17 : 20.5;
                        var wrap = new ShadowingWrapPanel { HorizontalSpacing = 5, VerticalSpacing = 6 };
                        foreach (var tok in report.Tokens)
                        {
                            string clean = ShadowingTextSplitter.CleanLookupToken(tok.Expected);
                            var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
                            sp.Children.Add(L10n.Skip(new TextBlock
                            {
                                Text = tok.Expected,
                                FontFamily = latinSerif,
                                FontSize = fs,
                                Foreground = ThemeHelper.Brush(tok.Kind == ShadowTokenKind.Matched ? pal.Ok : pal.Coral),
                                TextDecorations = tok.Kind switch
                                {
                                    ShadowTokenKind.Missed => TextDecorations.Strikethrough,
                                    ShadowTokenKind.Substituted => TextDecorations.Underline,
                                    _ => TextDecorations.None,
                                },
                                VerticalAlignment = VerticalAlignment.Bottom,
                            }));
                            if (tok.Kind == ShadowTokenKind.Substituted && !string.IsNullOrWhiteSpace(tok.Heard))
                            {
                                sp.Children.Add(L10n.Skip(new TextBlock
                                {
                                    Text = $"({tok.Heard})",
                                    FontSize = 11.5,
                                    Foreground = ThemeHelper.Brush(pal.Muted),
                                    VerticalAlignment = VerticalAlignment.Bottom,
                                    Margin = new Thickness(0, 0, 0, 2),
                                }));
                            }
                            var wb = MakeFlatButton(sp, double.NaN, new Thickness(2, 1, 2, 1), Colors.Transparent, Colors.Transparent, 0, 5, () =>
                            {
                                if (!string.IsNullOrEmpty(clean)) EnterDrill(clean);
                            });
                            wrap.Children.Add(wb);
                        }
                        pStack.Children.Add(wrap);
                    }

                    // Score & feedback
                    int pct = (int)report.AccuracyPct;
                    Color scoreColor = pct >= 80 ? pal.Ok : (pct >= 60 ? pal.Warn : pal.Coral);
                    var seen = new HashSet<string>(StringComparer.Ordinal);
                    var issues = new List<(string Expected, string? Heard, bool Missed)>();
                    foreach (var tok in report.Tokens)
                    {
                        if (tok.Kind == ShadowTokenKind.Matched) continue;
                        string label = ShadowingTextSplitter.CleanLookupToken(tok.Expected);
                        if (string.IsNullOrEmpty(label)) label = tok.Expected;
                        string? heard = string.IsNullOrWhiteSpace(tok.Heard) ? null : tok.Heard.Trim();
                        string key = $"{label.ToLowerInvariant()}|{(tok.Kind == ShadowTokenKind.Missed ? "m" : heard ?? "")}";
                        if (seen.Add(key))
                            issues.Add((label, heard, tok.Kind == ShadowTokenKind.Missed || heard is null));
                    }

                    pStack.Children.Add(new Border { Height = 0.75, Background = ThemeHelper.Brush(pal.Hairline) });
                    var scoreRow = new Grid { ColumnSpacing = 8 };
                    scoreRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    scoreRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var meta = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
                    meta.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), Background = ThemeHelper.Brush(scoreColor) });
                    meta.Children.Add(L10n.Skip(new TextBlock { Text = $"{pct}%", FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(scoreColor) }));
                    if (report.PaceRatio is { } pace)
                        meta.Children.Add(L10n.Skip(new TextBlock { Text = $"· {pace:0.00}× {L10n.T("语速")}", FontSize = 12, Foreground = ThemeHelper.Brush(pal.Secondary) }));
                    meta.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = issues.Count == 0 ? $"· {L10n.T("全句准确")}" : $"· {issues.Count} {L10n.T("处待纠正")}",
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(pal.Muted),
                    }));
                    if (report.HesitationCount > 0)
                        meta.Children.Add(L10n.Skip(new TextBlock { Text = $"· {L10n.T("卡顿")} {report.HesitationCount}", FontSize = 12, Foreground = ThemeHelper.Brush(pal.Muted) }));
                    Grid.SetColumn(meta, 0);
                    scoreRow.Children.Add(meta);

                    if (!string.IsNullOrEmpty(ActiveWavPath()))
                    {
                        var mineBtn = MakeChip(playingMine ? "stop" : "play", playingMine ? L10n.T("停止") : L10n.T("回听我的"), false, true, TogglePlayMine);
                        Grid.SetColumn(mineBtn, 1);
                        scoreRow.Children.Add(mineBtn);
                    }
                    pStack.Children.Add(scoreRow);

                    if (pct < 60)
                    {
                        var coachGrid = new Grid { ColumnSpacing = 8 };
                        coachGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        coachGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        coachGrid.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = baseMode == ShadowingPracticeMode.Para && paraWhole
                                ? L10n.T("整段偏差较多，可切「逐句练」或先慢听")
                                : L10n.T("偏差较多，先慢放听一遍会更轻松"),
                            FontSize = 12,
                            Foreground = ThemeHelper.Brush(pal.Coral),
                            TextWrapping = TextWrapping.Wrap,
                            VerticalAlignment = VerticalAlignment.Center,
                        }));
                        var coachBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                        if (baseMode == ShadowingPracticeMode.Para && paraWhole && items.Count > 1)
                        {
                            coachBtns.Children.Add(MakeFlatButton(
                                L10n.Skip(new TextBlock { Text = L10n.T("切逐句练"), FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(pal.Coral) }),
                                26, new Thickness(9, 0, 9, 0), pal.Surface, pal.CoralEdge, 0.75, 13,
                                () => { StopAllActive(); paraWhole = false; rebuild(); }));
                        }
                        coachBtns.Children.Add(MakeFlatButton(
                            L10n.Skip(new TextBlock { Text = L10n.T("0.75× 慢听"), FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(pal.Coral) }),
                            26, new Thickness(9, 0, 9, 0), pal.Surface, pal.CoralEdge, 0.75, 13,
                            () => { speed = 0.75; PlayOriginalAt(0.75); }));
                        Grid.SetColumn(coachBtns, 1);
                        coachGrid.Children.Add(coachBtns);
                        pStack.Children.Add(new Border
                        {
                            Padding = new Thickness(12, 9, 12, 9),
                            CornerRadius = new CornerRadius(10),
                            Background = ThemeHelper.Brush(pal.CoralSoft),
                            BorderBrush = ThemeHelper.Brush(pal.CoralEdge),
                            BorderThickness = new Thickness(0.5),
                            Child = coachGrid,
                        });
                    }

                    if (issues.Count > 0)
                    {
                        var issueWrapSection = new StackPanel { Spacing = 7 };
                        var captionGrid = new Grid();
                        captionGrid.Children.Add(L10n.Skip(new TextBlock { Text = L10n.T("待纠正词"), FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(pal.Muted), HorizontalAlignment = HorizontalAlignment.Left }));
                        captionGrid.Children.Add(L10n.Skip(new TextBlock { Text = L10n.T("点击可单独精练该词"), FontSize = 11, Foreground = ThemeHelper.Brush(pal.Muted), HorizontalAlignment = HorizontalAlignment.Right }));
                        issueWrapSection.Children.Add(captionGrid);

                        var chipWrap = new ShadowingWrapPanel { HorizontalSpacing = 6, VerticalSpacing = 6 };
                        foreach (var issue in issues)
                        {
                            string targetWord = issue.Expected;
                            var csp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
                            csp.Children.Add(new Border { Width = 4.5, Height = 4.5, CornerRadius = new CornerRadius(2.25), Background = ThemeHelper.Brush(pal.Coral) });
                            csp.Children.Add(L10n.Skip(new TextBlock { Text = issue.Expected, FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(pal.Ink) }));
                            csp.Children.Add(L10n.Skip(new TextBlock { Text = issue.Missed ? L10n.T("漏读") : $"→ {issue.Heard}", FontSize = 11, Foreground = ThemeHelper.Brush(pal.Muted) }));
                            chipWrap.Children.Add(MakeFlatButton(csp, 28, new Thickness(10, 0, 10, 0), pal.ChipBg, pal.Hairline, 0.6, 14, () => EnterDrill(targetWord)));
                        }
                        issueWrapSection.Children.Add(chipWrap);
                        pStack.Children.Add(issueWrapSection);
                    }

                    if (report.ExtraWords.Length > 0)
                    {
                        pStack.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = $"{L10n.T("多出/语气词")}：{string.Join("、", report.ExtraWords)}",
                            FontSize = 11.5,
                            Foreground = ThemeHelper.Brush(pal.Muted),
                            TextWrapping = TextWrapping.Wrap,
                        }));
                    }
                }
                else if (isUnspaced)
                {
                    pStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = text,
                        FontFamily = serif,
                        FontSize = dense ? 17.5 : 21,
                        LineHeight = dense ? 29 : 34,
                        Foreground = ThemeHelper.Brush(pal.Ink),
                        TextWrapping = TextWrapping.Wrap,
                    }));
                }
                else
                {
                    var wrap = new ShadowingWrapPanel { HorizontalSpacing = 4.5, VerticalSpacing = 6 };
                    double fs = dense ? 17.5 : 21.5;
                    foreach (string w in text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
                    {
                        string clean = ShadowingTextSplitter.CleanLookupToken(w);
                        wrap.Children.Add(MakeFlatButton(
                            L10n.Skip(new TextBlock { Text = w, FontFamily = latinSerif, FontSize = fs, Foreground = ThemeHelper.Brush(pal.Ink) }),
                            double.NaN, new Thickness(2, 1, 2, 1), Colors.Transparent, Colors.Transparent, 0, 5,
                            () => { if (!string.IsNullOrEmpty(clean)) EnterDrill(clean); }));
                    }
                    pStack.Children.Add(wrap);
                }
                scroll.Content = pStack;
            }
            Grid.SetRow(scroll, 1);
            root.Children.Add(scroll);

            // Live status strip
            var statusRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 7,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                MinHeight = 28,
                Padding = new Thickness(18, 0, 18, 6),
            };
            if (analyzing)
            {
                statusRow.Children.Add(new ProgressRing { Width = 12, Height = 12, IsActive = true });
                statusRow.Children.Add(L10n.Skip(new TextBlock { Text = L10n.T("正在比对逐词发音与语速…"), FontSize = 11.5, Foreground = ThemeHelper.Brush(pal.Muted) }));
            }
            else if (recording)
            {
                if (recClockText.Parent is Panel oldClockParent)
                    oldClockParent.Children.Remove(recClockText);
                statusRow.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), Background = ThemeHelper.Brush(pal.OrbRec) });
                statusRow.Children.Add(recClockText);
            }
            else if (!string.IsNullOrWhiteSpace(errorHint))
            {
                statusRow.Children.Add(new Border { Width = 5.5, Height = 5.5, CornerRadius = new CornerRadius(2.75), Background = ThemeHelper.Brush(pal.Coral) });
                statusRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = errorHint,
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(pal.Secondary),
                    MaxLines = 2,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
            }
            else if (report is null)
            {
                statusRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = wordView
                        ? L10n.T("点单词或左侧按钮听读音，再点麦克风跟读")
                        : L10n.T("点下方麦克风开口，或先听一遍原句"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(pal.Muted),
                }));
            }
            Grid.SetRow(statusRow, 2);
            root.Children.Add(statusRow);

            // Bottom thumb bar
            var footerStack = new StackPanel { Spacing = 0 };
            footerStack.Children.Add(new Border { Height = 0.75, Background = ThemeHelper.Brush(pal.Hairline) });
            var bar = new Grid { Padding = new Thickness(18, 12, 18, 12), Background = ThemeHelper.Brush(pal.Surface) };
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            bool prevEnabled = canStepNow && currentIndex > 0;
            var prevBtn = MakeFlatButton(
                YYIcons.Make("chevron-left", 13, ThemeHelper.Brush(prevEnabled ? pal.Ink : pal.Muted)),
                36, new Thickness(0), pal.Surface, pal.Hairline, 0.8, 18,
                () => JumpTo(currentIndex - 1));
            prevBtn.Width = 36;
            prevBtn.IsEnabled = prevEnabled;
            prevBtn.Opacity = canStepNow ? (prevEnabled ? 1.0 : 0.45) : 0.0;
            prevBtn.IsHitTestVisible = canStepNow;
            AutomationProperties.SetName(prevBtn, L10n.T("上一句"));
            Grid.SetColumn(prevBtn, 0);
            bar.Children.Add(prevBtn);

            var centerActs = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 14,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var listenSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            listenSp.Children.Add(YYIcons.Make(playingOriginal ? "stop" : "speaker", playingOriginal ? 11 : 13, ThemeHelper.Brush(pal.Ink)));
            listenSp.Children.Add(L10n.Skip(new TextBlock
            {
                Text = playingOriginal
                    ? L10n.T("停止播放")
                    : (wordView ? L10n.T("听发音") : L10n.T("听原句")),
                FontSize = 13,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(pal.Ink),
            }));
            var listenBtn = MakeFlatButton(listenSp, 40, new Thickness(16, 0, 16, 0), pal.Surface, pal.Hairline, 0.9, 20, () =>
            {
                if (playingOriginal) { StopOriginal(); rebuild(); }
                else PlayOriginalAt(speed);
            });
            listenBtn.IsEnabled = !recording;
            centerActs.Children.Add(listenBtn);

            object orbGlyph = analyzing
                ? new ProgressRing { Width = 18, Height = 18, IsActive = true }
                : recording
                    ? new Border { Width = 16, Height = 16, CornerRadius = new CornerRadius(4), Background = ThemeHelper.Brush(Colors.White) }
                    : YYIcons.Make("mic", 18, ThemeHelper.Brush(pal.Ink));
            var orbBtn = MakeFlatButton(
                orbGlyph,
                52,
                new Thickness(0),
                recording ? pal.OrbRec : pal.OrbFill,
                recording ? pal.OrbRecRing : pal.OrbEdge,
                recording ? 4.0 : 0.85,
                26,
                () => _ = ToggleRecordAsync());
            orbBtn.Width = 52;
            orbBtn.IsEnabled = !analyzing;
            AutomationProperties.SetName(orbBtn, recording ? L10n.T("停止跟读") : L10n.T("开始跟读"));
            centerActs.Children.Add(orbBtn);

            Grid.SetColumn(centerActs, 1);
            bar.Children.Add(centerActs);

            bool nextEnabled = canStepNow && currentIndex + 1 < items.Count;
            var nextBtn = MakeFlatButton(
                YYIcons.Make("chevron-right", 13, ThemeHelper.Brush(nextEnabled ? pal.Ink : pal.Muted)),
                36, new Thickness(0), pal.Surface, pal.Hairline, 0.8, 18,
                () => JumpTo(currentIndex + 1));
            nextBtn.Width = 36;
            nextBtn.IsEnabled = nextEnabled;
            nextBtn.Opacity = canStepNow ? (nextEnabled ? 1.0 : 0.45) : 0.0;
            nextBtn.IsHitTestVisible = canStepNow;
            AutomationProperties.SetName(nextBtn, L10n.T("下一句"));
            Grid.SetColumn(nextBtn, 2);
            bar.Children.Add(nextBtn);

            footerStack.Children.Add(bar);
            Grid.SetRow(footerStack, 3);
            root.Children.Add(footerStack);

            card.Child = root;
        };

        rebuild();
        return (overlay, DisposeAll);
    }

    private sealed record ShadowingDrillState(string Word, ShadowingWordInfo? Info, bool Saved);

    private readonly record struct ShadowingPalette(
        Color Surface,
        Color Inset,
        Color ChipBg,
        Color Hairline,
        Color Ink,
        Color Secondary,
        Color Muted,
        Color Ok,
        Color OkSoft,
        Color OkEdge,
        Color Warn,
        Color Coral,
        Color CoralSoft,
        Color CoralEdge,
        Color OrbFill,
        Color OrbEdge,
        Color OrbRec,
        Color OrbRecRing,
        Color Scrim)
    {
        public static ShadowingPalette For(bool dark) => dark
            ? new(
                Surface: Color.FromArgb(255, 28, 29, 33),
                Inset: Color.FromArgb(255, 38, 40, 47),
                ChipBg: Color.FromArgb(255, 35, 37, 43),
                Hairline: Color.FromArgb(26, 255, 255, 255),
                Ink: Color.FromArgb(255, 242, 243, 245),
                Secondary: Color.FromArgb(255, 169, 172, 184),
                Muted: Color.FromArgb(255, 120, 123, 135),
                Ok: Color.FromArgb(255, 78, 194, 141),
                OkSoft: Color.FromArgb(36, 78, 194, 141),
                OkEdge: Color.FromArgb(61, 78, 194, 141),
                Warn: Color.FromArgb(255, 223, 173, 91),
                Coral: Color.FromArgb(255, 239, 123, 112),
                CoralSoft: Color.FromArgb(31, 239, 123, 112),
                CoralEdge: Color.FromArgb(66, 239, 123, 112),
                OrbFill: Color.FromArgb(255, 42, 44, 51),
                OrbEdge: Color.FromArgb(31, 255, 255, 255),
                OrbRec: Color.FromArgb(255, 214, 90, 77),
                OrbRecRing: Color.FromArgb(64, 214, 90, 77),
                Scrim: Color.FromArgb(133, 0, 0, 0))
            : new(
                Surface: Color.FromArgb(255, 255, 255, 255),
                Inset: Color.FromArgb(255, 241, 241, 243),
                ChipBg: Color.FromArgb(255, 245, 245, 247),
                Hairline: Color.FromArgb(22, 18, 20, 24),
                Ink: Color.FromArgb(255, 24, 25, 29),
                Secondary: Color.FromArgb(255, 91, 94, 104),
                Muted: Color.FromArgb(255, 138, 141, 152),
                Ok: Color.FromArgb(255, 31, 122, 82),
                OkSoft: Color.FromArgb(23, 31, 122, 82),
                OkEdge: Color.FromArgb(56, 31, 122, 82),
                Warn: Color.FromArgb(255, 158, 107, 30),
                Coral: Color.FromArgb(255, 194, 65, 54),
                CoralSoft: Color.FromArgb(17, 194, 65, 54),
                CoralEdge: Color.FromArgb(46, 194, 65, 54),
                OrbFill: Color.FromArgb(255, 239, 239, 242),
                OrbEdge: Color.FromArgb(24, 18, 20, 24),
                OrbRec: Color.FromArgb(255, 201, 75, 62),
                OrbRecRing: Color.FromArgb(64, 201, 75, 62),
                Scrim: Color.FromArgb(41, 18, 20, 24));
    }
}

public enum ShadowingPracticeMode { Word, Phrase, Para, Stream }

public sealed record ShadowingPracticeItem(string Id, string Text, double? DurationSec = null, string? Subtitle = null);

public sealed record ShadowingWordInfo(string? Phonetic, string? Meaning);

public sealed class ShadowingPracticeRequest
{
    public required LibraryService Library { get; init; }
    public required ShadowingPracticeMode Mode { get; init; }
    public required IReadOnlyList<ShadowingPracticeItem> Items { get; init; }
    public int InitialIndex { get; init; }
    public required string FullText { get; init; }
    public string? ContextSentence { get; init; }
    public ShadowingWordInfo? InitialWordInfo { get; init; }
    public required string Language { get; init; }
    public required Action<ShadowingPracticeItem, double, bool, Action> OnPlayOriginal { get; init; }
    public required Action OnStopOriginal { get; init; }
    public Func<string, ShadowingWordInfo?>? OnLookupWord { get; init; }
    public Func<string, bool>? IsWordSaved { get; init; }
    public Func<string, ShadowingWordInfo?, string?, bool, bool>? OnToggleVocab { get; init; }
}

public static class ShadowingTextSplitter
{
    private static readonly char[] Terminators = ['。', '！', '？', '!', '?', ';', '；'];
    private static readonly char[] Closers = ['”', '’', '"', '\'', '」', '』', ')', '）', '】', ']'];
    private static readonly char[] InternalBreaks = ['。', '！', '？', '.', '!', '?', ';', '；', '，', ',', '：', ':', '\n', '\r'];

    public static bool ContainsHan(string text)
    {
        foreach (char c in text)
        {
            if ((c >= '\u4E00' && c <= '\u9FFF')
                || (c >= '\u3400' && c <= '\u4DBF'))
                return true;
        }
        return false;
    }

    public static bool ContainsKana(string text)
    {
        foreach (char c in text)
        {
            if (c >= '\u3040' && c <= '\u30FF')
                return true;
        }
        return false;
    }

    public static bool ContainsHangul(string text)
    {
        foreach (char c in text)
        {
            if ((c >= '\uAC00' && c <= '\uD7AF')
                || (c >= '\u1100' && c <= '\u11FF')
                || (c >= '\u3130' && c <= '\u318F'))
                return true;
        }
        return false;
    }

    /// <summary>True when text contains unspaced CJK ideographs or Japanese kana (excludes space-separated Korean Hangul).</summary>
    public static bool ContainsCjk(string text) => ContainsHan(text) || ContainsKana(text);

    public static bool IsUnspacedLanguage(string language, string text)
    {
        string primary = (language ?? "").Split(['-', '_'], StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.ToLowerInvariant() ?? "";
        if (primary is "zh" or "ja" or "yue") return true;
        if (primary == "ko") return false;
        return string.IsNullOrEmpty(primary) || primary == "auto" ? ContainsCjk(text) : false;
    }

    public static string EffectiveLanguage(string language, string text)
    {
        string norm = CohereListener.NormalizeRequestLanguage(language);
        if (norm != "auto") return norm;
        if (ContainsKana(text)) return "ja";
        if (ContainsHangul(text)) return "ko";
        if (ContainsHan(text)) return "zh";
        return "en";
    }

    public static string CleanLookupToken(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        int start = 0;
        int end = raw.Length - 1;
        while (start <= end && (char.IsWhiteSpace(raw[start]) || char.IsPunctuation(raw[start]) || char.IsSymbol(raw[start]))) start++;
        while (end >= start && (char.IsWhiteSpace(raw[end]) || char.IsPunctuation(raw[end]) || char.IsSymbol(raw[end]))) end--;
        return start <= end ? raw.Substring(start, end - start + 1) : "";
    }

    public static bool IsSingleWord(string text)
    {
        string trimmed = text.Trim();
        if (trimmed.Length == 0) return false;
        if (trimmed.Length > 1 && trimmed.AsSpan(0, trimmed.Length - 1).IndexOfAny(InternalBreaks) >= 0) return false;
        string core = CleanLookupToken(trimmed);
        if (core.Length == 0) return false;
        if (ContainsCjk(core)) return core.Length <= 4 && !core.Any(char.IsWhiteSpace);
        string[] parts = core.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        return parts.Length == 1 && core.Length <= 32;
    }

    public static List<string> SplitSentences(string raw)
    {
        string normalized = raw.Replace("\r\n", "\n").Trim();
        var list = new List<string>();
        if (normalized.Length == 0) return list;
        var sb = new System.Text.StringBuilder();
        void Flush()
        {
            string s = sb.ToString().Trim();
            if (s.Length > 0) list.Add(s);
            sb.Clear();
        }
        for (int i = 0; i < normalized.Length; i++)
        {
            char ch = normalized[i];
            if (ch == '\n') { Flush(); continue; }
            sb.Append(ch);
            bool isPeriodEnd = ch == '.' && (i + 1 == normalized.Length || char.IsWhiteSpace(normalized[i + 1]) || Array.IndexOf(Closers, normalized[i + 1]) >= 0);
            if (Array.IndexOf(Terminators, ch) >= 0 || isPeriodEnd)
            {
                while (i + 1 < normalized.Length && Array.IndexOf(Closers, normalized[i + 1]) >= 0)
                {
                    i++;
                    sb.Append(normalized[i]);
                }
                Flush();
            }
        }
        Flush();
        return list;
    }

    public static (ShadowingPracticeMode Mode, List<ShadowingPracticeItem> Items, string FullText) Classify(string raw, bool forceWord = false)
    {
        string trimmed = (raw ?? "").Trim();
        if (trimmed.Length == 0) return (ShadowingPracticeMode.Phrase, [], "");
        if (forceWord || IsSingleWord(trimmed))
        {
            string clean = CleanLookupToken(trimmed);
            string word = forceWord && clean.Length > 0 ? clean : trimmed;
            return (ShadowingPracticeMode.Word, [new ShadowingPracticeItem("word-0", word)], word);
        }
        var segments = SplitSentences(trimmed);
        if (segments.Count >= 2)
        {
            var items = segments.Select((s, i) => new ShadowingPracticeItem($"seg-{i}", s)).ToList();
            return (ShadowingPracticeMode.Para, items, trimmed);
        }
        string single = segments.Count == 1 ? segments[0] : trimmed;
        return (ShadowingPracticeMode.Phrase, [new ShadowingPracticeItem("phrase-0", single)], single);
    }
}

internal sealed class ShadowingWrapPanel : Panel
{
    public double HorizontalSpacing { get; set; } = 6;
    public double VerticalSpacing { get; set; } = 6;
    public bool Centered { get; set; }

    protected override Size MeasureOverride(Size availableSize)
    {
        double maxW = double.IsInfinity(availableSize.Width) ? double.MaxValue : availableSize.Width;
        double x = 0, y = 0, rowH = 0, usedW = 0;
        var childAvail = new Size(maxW, double.PositiveInfinity);
        foreach (var child in Children)
        {
            child.Measure(childAvail);
            var ds = child.DesiredSize;
            if (x > 0 && x + ds.Width > maxW)
            {
                x = 0;
                y += rowH + VerticalSpacing;
                rowH = 0;
            }
            usedW = Math.Max(usedW, x + ds.Width);
            rowH = Math.Max(rowH, ds.Height);
            x += ds.Width + HorizontalSpacing;
        }
        return new Size(double.IsInfinity(availableSize.Width) ? usedW : availableSize.Width, y + rowH);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var rows = new List<List<UIElement>>();
        var current = new List<UIElement>();
        double rowW = 0;
        foreach (var child in Children)
        {
            double w = child.DesiredSize.Width;
            double added = current.Count == 0 ? w : HorizontalSpacing + w;
            if (current.Count > 0 && rowW + added > finalSize.Width + 0.5)
            {
                rows.Add(current);
                current = [child];
                rowW = w;
            }
            else
            {
                current.Add(child);
                rowW += added;
            }
        }
        if (current.Count > 0) rows.Add(current);

        double y = 0;
        foreach (var row in rows)
        {
            double totalW = row.Sum(c => c.DesiredSize.Width) + HorizontalSpacing * Math.Max(0, row.Count - 1);
            double rowH = row.Max(c => c.DesiredSize.Height);
            double x = Centered ? Math.Max(0, (finalSize.Width - totalW) / 2.0) : 0;
            foreach (var child in row)
            {
                var ds = child.DesiredSize;
                child.Arrange(new Rect(x, y + (rowH - ds.Height) / 2.0, ds.Width, ds.Height));
                x += ds.Width + HorizontalSpacing;
            }
            y += rowH + VerticalSpacing;
        }
        return finalSize;
    }
}
