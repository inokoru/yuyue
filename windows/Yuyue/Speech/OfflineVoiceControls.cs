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

    public async Task<bool> StartAsync(Func<bool>? stillRequested = null)
    {
        Dispose();
        try
        {
            var capture = new MediaCapture();
            await capture.InitializeAsync(new MediaCaptureInitializationSettings
            {
                StreamingCaptureMode = StreamingCaptureMode.Audio,
            });
            if (stillRequested is not null && !stillRequested())
            {
                capture.Dispose();
                return false;
            }
            var stream = new InMemoryRandomAccessStream();
            var profile = MediaEncodingProfile.CreateWav(AudioEncodingQuality.Low);
            profile.Audio.SampleRate = 16_000;
            profile.Audio.ChannelCount = 1;
            profile.Audio.BitsPerSample = 16;
            await capture.StartRecordToStreamAsync(profile, stream);
            _capture = capture;
            _lastMeterSize = 0;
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

    // Poll only new PCM in the in-memory WAV. Some drivers buffer until stop.
    public async Task<double?> ReadLevelAsync()
    {
        if (!IsRecording || _stream is not { } stream) return null;
        try
        {
            ulong size = stream.Size & ~1UL;
            if (size < 6444 || size <= _lastMeterSize) return null;
            _lastMeterSize = size;
            using var input = stream.GetInputStreamAt(size - 6400);
            using var reader = new DataReader(input) { ByteOrder = ByteOrder.LittleEndian };
            if (await reader.LoadAsync(6400) < 6400) return null;
            double energy = 0;
            for (int i = 0; i < 3200; i++)
            {
                double sample = reader.ReadInt16() / 32768.0;
                energy += sample * sample;
            }
            return 10 * Math.Log10(Math.Max(1e-10, energy / 3200));
        }
        catch { return null; }
    }
    private ulong _lastMeterSize;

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
    /// <summary>Central entry-point switch for the oral shadowing UI.</summary>
    public const bool ShadowingFeatureEnabled = true;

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
            return null;

        return await Task.Run(() => YuyueCoreMethods.EvaluateShadowing(
            referenceText,
            heard,
            normLang,
            referenceDurationSec is > 0.2 ? referenceDurationSec : null), ct);
    }

    private enum ShadowFollowUp { None, Record, Compare }

    public static (Grid Overlay, Action Dispose) CreateShadowingPracticeOverlay(
        ShadowingPracticeRequest request,
        bool dark,
        Action onClose)
    {
        var pal = ThemeHelper.Palette(dark);
        var appTint = request.Library.Prefs.Tint;
        var buttons = ThemeHelper.ButtonPalette(appTint.Id, dark);
        var resources = Application.Current.Resources;
        var textStyle = (Style)resources["YYTextActionButtonStyle"];
        var iconStyle = (Style)resources["YYToolbarIconButtonStyle"];
        var controlRadius = (CornerRadius)resources["ControlCornerRadius"];
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        var latinSerif = new FontFamily(YYFontFamily.LatinSerif.WindowsFamily());
        var mono = new FontFamily("Consolas, Cascadia Mono, Courier New");
        double[] speeds = [0.65, 0.75, 0.85, 1.0, 1.15];
        bool listenFirst = true, showTranslation = true, picking = false, starting = false;
        bool manualStop = false, playOnStep = false, metering = false;
        int voicedFrames = 0, quietFrames = 0;
        var pinned = new HashSet<string>(StringComparer.Ordinal);
        var followUp = ShadowFollowUp.None;
        var playbackToken = Guid.NewGuid();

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
        var playbackClock = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(45) };
        Action<double, double?>? paintProgress = null;
        playbackClock.Tick += (_, _) =>
        {
            if (disposed || paintProgress is null) return;
            double? fraction = null, seconds = null;
            if (playingOriginal)
                fraction = request.ReadOriginalProgress(ActiveItem(), drill is not null);
            else if (playingMine && clipPlayer is { } clip)
            {
                var session = clip.PlaybackSession;
                double duration = session.NaturalDuration.TotalSeconds;
                seconds = session.Position.TotalSeconds;
                if (duration > 0) fraction = seconds / duration;
            }
            if (fraction is double f && double.IsFinite(f)) paintProgress(Math.Clamp(f, 0, 1), seconds);
        };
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
            playbackToken = Guid.NewGuid();
            followUp = ShadowFollowUp.None;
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
            starting = false;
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
            playbackClock.Stop();
            paintProgress = null;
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
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            Background = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)112 : (byte)32, 0, 0, 0)),
            TabFocusNavigation = Microsoft.UI.Xaml.Input.KeyboardNavigationMode.Cycle,
        };
        ThemeHelper.ApplyControlThemeResources(overlay.Resources, dark, appTint);
        UiTypography.ApplyThemeFontResource(overlay.Resources);
        overlay.PointerPressed += (s, e) =>
        {
            if (ReferenceEquals(e.OriginalSource, overlay))
                RequestClose();
        };

        var card = new Border
        {
            MaxWidth = 420,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            CornerRadius = (CornerRadius)resources["OverlayCornerRadius"],
            Background = ThemeHelper.Brush(YYChrome.DialogSurface(dark)),
            BorderBrush = ThemeHelper.Brush(YYChrome.DialogEdge(dark)),
            BorderThickness = new Thickness(1),
            Margin = new Thickness(12),
        };
        ThemeHelper.ApplyElevation(card, overlay);
        overlay.Children.Add(card);
        overlay.Unloaded += (_, _) => DisposeAll();

        var recClockText = new TextBlock
        {
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(pal.T2),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Action rebuild = () => { };
        recTimer.Tick += async (_, _) =>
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
            if (manualStop || metering || micCapture is not { } mic) return;
            metering = true;
            double? db = await mic.ReadLevelAsync();
            metering = false;
            if (!recording || disposed || mic != micCapture || db is null) return;
            if (db >= -35) voicedFrames++;
            quietFrames = voicedFrames >= 2 && db < -42 ? quietFrames + 1 : 0;
            if (quietFrames >= 6) await ToggleRecordAsync();
        };

        Button Plain(object content, Action onClick, double height = 30, double padding = 6)
        {
            var button = new Button
            {
                Style = textStyle,
                Content = content,
                MinWidth = 0,
                MinHeight = double.IsNaN(height) ? 0 : height,
                Height = height,
                Padding = new Thickness(padding, 0, padding, 0),
                VerticalAlignment = VerticalAlignment.Center,
                UseSystemFocusVisuals = true,
            };
            button.Click += (_, _) => onClick();
            return button;
        }

        Button Toolbar(string icon, string label, Action? onClick = null, bool filled = false)
        {
            var button = new Button
            {
                Style = iconStyle,
                Content = YYIcons.Make(icon, 15, ThemeHelper.Brush(filled ? pal.T1 : pal.T2), filled),
                Padding = new Thickness(0),
                Width = 32,
                Height = 32,
                UseSystemFocusVisuals = true,
            };
            if (onClick is not null) button.Click += (_, _) => onClick();
            AutomationProperties.SetName(button, label);
            ToolTipService.SetToolTip(button, label);
            return button;
        }

        Button MakeChip(string icon, string label, bool selected, bool compact, Action onClick)
        {
            var fg = ThemeHelper.Brush(pal.T2);
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(YYIcons.Make(icon, 12, fg));
            row.Children.Add(L10n.Skip(new TextBlock
            {
                Text = label, FontSize = 12.5, Foreground = fg, VerticalAlignment = VerticalAlignment.Center,
            }));
            var button = YYChrome.MakeDialogButton(row, onClick, dark, appTint,
                kind: selected ? "active" : "secondary", height: compact ? 28 : 30, horizontalPadding: compact ? 8 : 10);
            button.UseSystemFocusVisuals = true;
            AutomationProperties.SetName(button, label);
            return button;
        }

        void PlayOriginalAt(double rate, ShadowFollowUp next = ShadowFollowUp.None)
        {
            if (recording || analyzing || starting || disposed) return;
            StopMine();
            StopOriginal();
            errorHint = null;
            var token = playbackToken;
            followUp = next;
            playingOriginal = true;
            var dq = overlay.DispatcherQueue;
            rebuild();
            request.OnPlayOriginal(ActiveItem(), rate, drill is not null, success =>
            {
                dq.TryEnqueue(async () =>
                {
                    if (success && next != ShadowFollowUp.None) await Task.Delay(250);
                    if (disposed || playbackToken != token) return;
                    playingOriginal = false;
                    followUp = ShadowFollowUp.None;
                    if (!success) errorHint = L10n.T("原声播放失败");
                    else if (next == ShadowFollowUp.Record) { await ToggleRecordAsync(); return; }
                    else if (next == ShadowFollowUp.Compare) { TogglePlayMine(); return; }
                    rebuild();
                });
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
            int previous = currentIndex;
            currentIndex = items.Count > 0 ? Math.Clamp(idx, 0, items.Count - 1) : 0;
            if (playOnStep && previous != currentIndex) PlayOriginalAt(speed);
            else rebuild();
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
            PlayOriginalAt(Math.Min(speed, 0.75));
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
            if (starting || analyzing || disposed) return;
            if (!recording)
            {
                StopOriginal();
                StopMine();
                errorHint = null;
                var startToken = attemptToken = Guid.NewGuid();
                var cap = new OfflineMicCapture();
                starting = true;
                rebuild();
                bool started = false;
                try
                {
                    started = await cap.StartAsync(() => !disposed && attemptToken == startToken);
                }
                catch (OperationCanceledException) { }
                catch (Exception ex)
                {
                    if (!disposed && attemptToken == startToken)
                        errorHint = UserErrorFormatter.Format(ex, "无法打开麦克风，请检查系统麦克风权限");
                }
                if (disposed || attemptToken != startToken)
                {
                    cap.Dispose();
                    return;
                }
                starting = false;
                if (!started)
                {
                    cap.Dispose();
                    errorHint ??= L10n.T("无法打开麦克风，请检查系统麦克风权限");
                    rebuild();
                    return;
                }
                micCapture = cap;
                recording = true;
                voicedFrames = quietFrames = 0;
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
                if (inDrill)
                {
                    drillReport = null;
                    TryDeleteFile(ref drillWavPath);
                    drillWavPath = WriteTempWav(captured.Value.WavBytes);
                }
                else
                {
                    reports.Remove(itemNow.Id);
                    TryDeleteFile(ref lastWavPath);
                    lastWavPath = WriteTempWav(captured.Value.WavBytes);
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
                    else
                    {
                        reports[itemNow.Id] = report;
                        if (report.AccuracyPct == 100) pinned.Remove(itemNow.Id);
                    }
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
            playbackClock.Stop();
            paintProgress = null;
            bool wordView = IsWordView();
            bool canStepNow = CanStep();
            var item = ActiveItem();
            var report = ActiveReport();
            string effLang = ShadowingTextSplitter.EffectiveLanguage(request.Language, item.Text);

            bool busy = recording || starting || analyzing;
            bool hasClip = !string.IsNullOrEmpty(ActiveWavPath());
            // Let the text viewport yield first in a short reader window.
            card.MaxHeight = picking ? 376 : wordView ? (hasClip ? 376 : 336)
                : (paraWhole || item.Text.Length > 105 ? 352 : 272) + (report is null ? 0 : 64) + (errorHint is null ? 0 : 32);

            TextBlock Caption(string text, double size = 13, Color? color = null) =>
                L10n.Skip(new TextBlock
                {
                    Text = text, FontSize = size, Foreground = ThemeHelper.Brush(color ?? pal.T2),
                    VerticalAlignment = VerticalAlignment.Center,
                });
            MenuFlyoutItem Option(string title, Action action)
            {
                var option = new MenuFlyoutItem { Text = title };
                option.Click += (_, _) => action();
                return option;
            }
            var root = new Grid();
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var header = new Grid { Padding = new Thickness(20, 12, 12, 6), ColumnSpacing = 6 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var left = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
            if (drill is not null)
                left.Children.Add(MakeChip("chevron-left", L10n.T("返回句中"), false, false, ExitDrill));
            else
            {
                left.Children.Add(YYIcons.Make("waveform", 16, ThemeHelper.Brush(pal.T2)));
                var title = Caption(wordView ? L10n.T("单词跟读") : L10n.T("跟读"), 15, pal.T1);
                title.FontWeight = FontWeights.SemiBold;
                left.Children.Add(title);
                if (canStepNow)
                {
                    var position = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                    position.Children.Add(Caption($"{currentIndex + 1} / {items.Count}"));
                    position.Children.Add(YYIcons.Make("chevron-down", 11, ThemeHelper.Brush(pal.T3)));
                    var picker = Plain(position, () => { StopOriginal(); StopMine(); picking = !picking; rebuild(); });
                    picker.IsEnabled = !busy;
                    left.Children.Add(picker);
                }
            }
            if (!picking && !string.IsNullOrWhiteSpace(item.Subtitle))
            {
                var sub = Caption(item.Subtitle, 11, pal.T3);
                Grid.SetColumn(sub, 1);
                sub.TextTrimming = TextTrimming.CharacterEllipsis;
                header.Children.Add(sub);
            }
            header.Children.Add(left);
            var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, HorizontalAlignment = HorizontalAlignment.Right };
            Grid.SetColumn(right, 2);
            if (canStepNow && !picking)
            {
                var save = Toolbar("bookmark", L10n.T("本轮待练"), () =>
                {
                    if (!pinned.Add(item.Id)) pinned.Remove(item.Id);
                    rebuild();
                }, pinned.Contains(item.Id));
                right.Children.Add(save);
            }
            if (!picking)
            {
                var menu = new MenuFlyout();
                menu.Items.Add(Option(listenFirst ? L10n.T("直接跟读") : L10n.T("听后跟读"), () => { listenFirst = !listenFirst; rebuild(); }));
                var manual = new ToggleMenuFlyoutItem { Text = L10n.T("手动结束录音"), IsChecked = manualStop };
                manual.Click += (_, _) => manualStop = manual.IsChecked;
                menu.Items.Add(manual);
                if (canStepNow)
                {
                    var auto = new ToggleMenuFlyoutItem { Text = L10n.T("切句时播放原声"), IsChecked = playOnStep };
                    auto.Click += (_, _) => playOnStep = auto.IsChecked;
                    menu.Items.Add(auto);
                }
                if (!wordView)
                {
                    menu.Items.Add(Option(blindListen ? L10n.T("查看原文") : L10n.T("盲听"), () => { blindListen = !blindListen; peekRevealed = false; rebuild(); }));
                    if (!string.IsNullOrWhiteSpace(item.Translation))
                        menu.Items.Add(Option(showTranslation ? L10n.T("隐藏译文") : L10n.T("显示译文"), () => { showTranslation = !showTranslation; rebuild(); }));
                    if (baseMode == ShadowingPracticeMode.Para)
                        menu.Items.Add(Option(paraWhole ? L10n.T("逐句练") : L10n.T("整段连读"), () => { paraWhole = !paraWhole; JumpTo(currentIndex); }));
                }
                var more = Toolbar("more", L10n.T("跟读设置"));
                more.Flyout = menu;
                more.IsEnabled = !busy && !playingOriginal;
                UiTypography.ApplyFlyout(menu);
                right.Children.Add(more);
            }
            var close = YYChrome.MakeDialogCloseButton(RequestClose, dark);
            close.UseSystemFocusVisuals = true;
            right.Children.Add(close);
            header.Children.Add(right);
            root.Children.Add(header);
            if (picking)
            {
                var list = new ListView { Margin = new Thickness(14, 0, 14, 12), IsItemClickEnabled = true, SelectionMode = ListViewSelectionMode.None };
                var indices = Enumerable.Range(0, items.Count).ToArray();
                var saved = indices.Where(i => pinned.Contains(items[i].Id)).ToArray();
                var order = saved.Concat(indices).ToArray();
                var rows = order.Select((i, row) =>
                {
                    string score = reports.TryGetValue(items[i].Id, out var result) ? $"  {result.AccuracyPct}%" : "";
                    return $"{(row < saved.Length ? "★ " : "")}{i + 1}   {(blindListen ? "" : items[i].Text)}{score}";
                }).ToArray();
                list.ItemsSource = rows;
                list.ItemClick += (_, args) =>
                {
                    int index = order[Array.IndexOf(rows, (string)args.ClickedItem)];
                    picking = false;
                    if (index != currentIndex) JumpTo(index);
                    else rebuild();
                };
                if (saved.Length == 0) list.Loaded += (_, _) => list.ScrollIntoView(rows[currentIndex]);
                Grid.SetRow(list, 1);
                root.Children.Add(list);
                UiTypography.ApplyTree(root);
                list.Loaded += (_, _) => list.Focus(FocusState.Programmatic);
                card.Child = root;
                return;
            }

            // Keep the same controls, scroll and focus while the playback head advances.
            var cues = new List<(double Start, int Offset, int End, Action<bool> SetActive)>();
            var bars = new List<Border>();
            var activeInk = ThemeHelper.Brush(buttons.InkSoft);
            var normalInk = ThemeHelper.Brush(pal.T1);
            var issueInk = ThemeHelper.Brush(pal.Warn);
            var aligned = ShadowingTextSplitter.AlignTokens(item.Text, report);
            var mistakes = aligned.Where(a => a.Token.Kind != ShadowTokenKind.Matched).ToArray();
            var timed = aligned.Where(a => a.Token.T1 > a.Token.T0).ToArray();
            FrameworkElement MarkedText(TextBlock line, int offset, string value, double? wordStart)
            {
                var layer = new Grid();
                layer.Children.Add(UiTypography.PreserveFont(L10n.Skip(line)));
                var dots = new Canvas { IsHitTestVisible = false };
                var marks = new List<(Run Token, Microsoft.UI.Xaml.Shapes.Line Dots)>();
                void AddRun(string part, double? start)
                {
                    bool missed = mistakes.Any(m => m.Start < offset + part.Length && offset < m.End);
                    var ink = missed ? issueInk : normalInk;
                    var run = new Run { Text = part, Foreground = ink };
                    line.Inlines.Add(run);
                    offset += part.Length;
                    Microsoft.UI.Xaml.Shapes.Line? underline = null;
                    if (missed)
                    {
                        underline = new Microsoft.UI.Xaml.Shapes.Line
                        {
                            Stroke = issueInk, StrokeThickness = 1.8, StrokeDashCap = PenLineCap.Round,
                            StrokeDashArray = new DoubleCollection { 0.1, 2.1 },
                        };
                        dots.Children.Add(underline);
                        marks.Add((run, underline));
                    }
                    if (start is double ratio) cues.Add((ratio, offset - part.Length, offset, active =>
                    {
                        run.Foreground = active ? activeInk : ink;
                        run.TextDecorations = active ? TextDecorations.Underline : TextDecorations.None;
                        if (underline is not null) underline.Visibility = active ? Visibility.Collapsed : Visibility.Visible;
                    }));
                }
                if (wordStart.HasValue) AddRun(value, wordStart);
                else
                {
                    foreach (var span in YuyueCoreMethods.CaptionTokenTimings(value))
                        AddRun(span.Text, span.Text.Any(char.IsLetterOrDigit) ? span.StartRatio : null);
                }
                if (marks.Count > 0)
                {
                    layer.Children.Add(dots);
                    void PositionDots()
                    {
                        foreach (var (token, mark) in marks)
                        {
                            var a = token.ContentStart.GetCharacterRect(LogicalDirection.Forward);
                            var b = token.ContentEnd.GetCharacterRect(LogicalDirection.Backward);
                            if (a.IsEmpty || b.IsEmpty) continue;
                            mark.X1 = Math.Min(a.Left, b.Left);
                            mark.X2 = Math.Max(a.Right, b.Right);
                            mark.Y1 = mark.Y2 = Math.Min(line.ActualHeight - 1, a.Bottom);
                        }
                    }
                    line.Loaded += (_, _) => PositionDots();
                    line.SizeChanged += (_, _) => PositionDots();
                }
                return layer;
            }
            FrameworkElement Wave()
            {
                var wave = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3 };
                var stroke = ThemeHelper.Brush(pal.T2);
                for (int i = 0; i < 48; i++)
                {
                    var bar = new Border
                    {
                        Width = 2, CornerRadius = new CornerRadius(1), Background = stroke, Opacity = 0.34,
                        Height = 3 + Math.Abs(Math.Sin(i * 0.41) * 10 + Math.Sin(i * 1.17) * 6),
                    };
                    bars.Add(bar);
                    wave.Children.Add(bar);
                }
                return new Viewbox { Child = wave, Stretch = Stretch.Fill, Height = 19 };
            }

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
                    Padding = new Thickness(24, 7, 24, 9),
                };
                var headline = MarkedText(new TextBlock
                {
                    FontFamily = isCjk ? serif : latinSerif,
                    FontSize = isCjk ? 32 : (word.Length > 16 ? 25 : 32),
                    TextAlignment = TextAlignment.Center,
                    TextWrapping = TextWrapping.Wrap,
                }, 0, word, 0);
                var wordBtn = Plain(headline, () => PlayOriginalAt(speed), double.NaN, 8);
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
                        Foreground = ThemeHelper.Brush(pal.T3),
                        HorizontalAlignment = HorizontalAlignment.Center,
                    }));
                }
                if (!string.IsNullOrWhiteSpace(info?.Meaning))
                {
                    wStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = info.Meaning,
                        FontSize = 13,
                        Foreground = ThemeHelper.Brush(pal.T2),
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
                    var feedback = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                    feedback.Children.Add(YYIcons.Make(isMatch ? "checkmark" : "speaker", 13, ThemeHelper.Brush(isMatch ? pal.Ok : pal.Warn)));
                    var message = Caption(verdict, 12.5);
                    message.TextWrapping = TextWrapping.Wrap;
                    message.MaxWidth = 280;
                    feedback.Children.Add(message);
                    feedback.HorizontalAlignment = HorizontalAlignment.Center;
                    wStack.Children.Add(feedback);
                }

                var chips = new ShadowingWrapPanel { HorizontalSpacing = 8, VerticalSpacing = 8, Centered = true, Margin = new Thickness(0, 6, 0, 0) };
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
                var centerHost = new Grid { MinHeight = 154 };
                centerHost.Children.Add(wStack);
                scroll.Content = centerHost;
            }
            else
            {
                string text = item.Text;
                bool dense = (baseMode == ShadowingPracticeMode.Para && paraWhole) || text.Length > 140;
                bool isUnspaced = ShadowingTextSplitter.IsUnspacedLanguage(effLang, text);
                var pStack = new StackPanel { Spacing = 8, Padding = new Thickness(20, 6, 20, 8) };

                if (blindListen && !peekRevealed && report is null)
                {
                    var veil = new StackPanel
                    {
                        Spacing = 12,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                    };
                    veil.Children.Add(YYIcons.Make("eye", 20, ThemeHelper.Brush(pal.T3)));
                    veil.Children.Add(L10n.Skip(new TextBlock { Text = L10n.T("盲听中 · 先听原句再开口跟读"), FontSize = 13, Foreground = ThemeHelper.Brush(pal.T2) }));
                    var peekBtn = MakeChip("eye", L10n.T("查看原文"), false, false, () => { peekRevealed = true; rebuild(); });
                    peekBtn.HorizontalAlignment = HorizontalAlignment.Center;
                    veil.Children.Add(peekBtn);
                    pStack.Children.Add(new Border
                    {
                        MinHeight = 88,
                        Padding = new Thickness(6),
                        CornerRadius = controlRadius,
                        Background = ThemeHelper.Brush(pal.Inset),
                        BorderBrush = ThemeHelper.Brush(pal.Line),
                        BorderThickness = new Thickness(1),
                        Child = veil,
                    });
                }
                else
                {
                    if (isUnspaced)
                    {
                        var line = new TextBlock { FontFamily = serif, FontSize = dense ? 17.5 : 21, LineHeight = 30,
                            Foreground = ThemeHelper.Brush(pal.T1), TextWrapping = TextWrapping.Wrap };
                        pStack.Children.Add(MarkedText(line, 0, text, null));
                    }
                    else
                    {
                        var wrap = new ShadowingWrapPanel { HorizontalSpacing = 5, VerticalSpacing = 4 };
                        int offset = 0;
                        var spans = YuyueCoreMethods.CaptionTokenTimings(text);
                        int spanIndex = 0, charIndex = 0;
                        foreach (var word in text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
                        {
                            offset = text.IndexOf(word, offset, StringComparison.Ordinal);
                            var label = new TextBlock { FontSize = dense ? 17.5 : 21, FontFamily = latinSerif, TextWrapping = TextWrapping.Wrap };
                            while (spanIndex < spans.Length && charIndex + spans[spanIndex].Text.Length <= offset)
                                charIndex += spans[spanIndex++].Text.Length;
                            var content = MarkedText(label, offset, word, spanIndex < spans.Length ? spans[spanIndex].StartRatio : 0);
                            offset += word.Length;
                            wrap.Children.Add(Plain(content, () => EnterDrill(word), double.NaN, 0));
                        }
                        pStack.Children.Add(wrap);
                    }
                    if (showTranslation && !string.IsNullOrWhiteSpace(item.Translation))
                    {
                        var translation = Caption(item.Translation, 14, pal.T3);
                        translation.TextWrapping = TextWrapping.Wrap;
                        pStack.Children.Add(translation);
                    }
                    if (report is not null)
                    {
                        var issues = report.Tokens.Where(t => t.Kind != ShadowTokenKind.Matched).DistinctBy(t => (t.Expected, t.Heard)).ToArray();
                        string meta = $"{(int)report.AccuracyPct}%";
                        if (report.PaceRatio is { } pace) meta += $"   {pace:0.00}×";
                        if (report.HesitationCount > 0) meta += $"   {L10n.T("卡顿")} {report.HesitationCount}";
                        if (issues.Length == 0) meta += $"   {L10n.T("全句准确")}";
                        pStack.Children.Add(Caption(meta, 12));
                        foreach (var issue in issues)
                        {
                            string detail = string.IsNullOrEmpty(issue.Heard) ? $"{L10n.T("未听到")} {issue.Expected}" : $"{issue.Expected} → {issue.Heard}";
                            var row = new Grid();
                            var label = Caption(detail, 13, pal.Warn);
                            label.Margin = new Thickness(0, 0, 65, 0);
                            label.TextTrimming = TextTrimming.CharacterEllipsis;
                            row.Children.Add(label);
                            var single = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
                            single.Children.Add(Caption(L10n.T("单练"), 12.5));
                            single.Children.Add(YYIcons.Make("chevron-right", 10, ThemeHelper.Brush(pal.T2)));
                            single.HorizontalAlignment = HorizontalAlignment.Right;
                            row.Children.Add(single);
                            var button = Plain(row, () => EnterDrill(issue.Expected), 29);
                            button.HorizontalAlignment = HorizontalAlignment.Stretch;
                            button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
                            pStack.Children.Add(button);
                        }
                    }
                }
                scroll.Content = pStack;
            }
            scroll.IsEnabled = !busy;
            Grid.SetRow(scroll, 1);
            root.Children.Add(scroll);

            // Live status strip
            var statusRow = new Grid
            {
                ColumnSpacing = 7,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                MinHeight = 28,
                Padding = new Thickness(18, 0, 18, 6),
            };
            statusRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            statusRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            if (analyzing || starting)
            {
                statusRow.Children.Add(new ProgressRing { Width = 12, Height = 12, IsActive = true });
                statusRow.Children.Add(L10n.Skip(new TextBlock { Text = starting ? L10n.T("正在准备麦克风…") : L10n.T("正在比对逐词发音与语速…"), FontSize = 11.5, Foreground = ThemeHelper.Brush(pal.T3) }));
            }
            else if (recording)
            {
                if (recClockText.Parent is Panel oldClockParent)
                    oldClockParent.Children.Remove(recClockText);
                statusRow.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), Background = ThemeHelper.Brush(pal.Danger) });
                statusRow.Children.Add(recClockText);
            }
            else if (!string.IsNullOrWhiteSpace(errorHint))
            {
                statusRow.Children.Add(new Border { Width = 5.5, Height = 5.5, CornerRadius = new CornerRadius(2.75), Background = ThemeHelper.Brush(pal.Danger) });
                statusRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = errorHint,
                    TextWrapping = TextWrapping.Wrap,
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(pal.T2),
                    MaxLines = 2,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
            }
            if (statusRow.Children.Count == 2 && statusRow.Children[1] is FrameworkElement statusText)
                Grid.SetColumn(statusText, 1);
            statusRow.Visibility = busy || errorHint is not null ? Visibility.Visible : Visibility.Collapsed;
            Grid.SetRow(statusRow, 2);
            root.Children.Add(statusRow);

            Button? playbackFocus = null;
            var footerStack = new StackPanel();
            if (!busy)
            {
                var audio = new Grid { Margin = new Thickness(16, 2, 16, 10), ColumnSpacing = 4 };
                audio.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                audio.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                audio.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                audio.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                void ToggleOriginal()
                {
                    if (playingOriginal) { StopOriginal(); rebuild(); }
                    else PlayOriginalAt(speed);
                }
                string playLabel = playingOriginal ? L10n.T("停止播放") : L10n.T("原声");
                var listen = Toolbar(playingOriginal ? "stop" : "play", playLabel, ToggleOriginal, filled: true);
                audio.Children.Add(listen);
                if (playingOriginal && followUp != ShadowFollowUp.Record) playbackFocus = listen;
                if (hasClip)
                {
                    var tracks = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                    tracks.Children.Add(Plain(Caption(L10n.T("原声"), 12.5), ToggleOriginal));
                    var mine = MakeChip(playingMine ? "stop" : "play", L10n.T("我的录音"), playingMine, true, TogglePlayMine);
                    tracks.Children.Add(mine);
                    if (playingMine) playbackFocus = mine;
                    var playback = new Grid { ColumnSpacing = 6 };
                    playback.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    playback.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    playback.Children.Add(tracks);
                    if (playingOriginal || playingMine)
                    {
                        var wave = Wave();
                        Grid.SetColumn(wave, 1);
                        playback.Children.Add(wave);
                    }
                    Grid.SetColumn(playback, 1);
                    audio.Children.Add(playback);
                    var compare = Plain(Caption(L10n.T("对比回听"), 12.5), () => PlayOriginalAt(speed, ShadowFollowUp.Compare));
                    Grid.SetColumn(compare, 2);
                    audio.Children.Add(compare);
                }
                else
                {
                    var replay = Plain(Wave(), ToggleOriginal);
                    replay.HorizontalAlignment = HorizontalAlignment.Stretch;
                    replay.HorizontalContentAlignment = HorizontalAlignment.Stretch;
                    replay.IsTabStop = false;
                    AutomationProperties.SetName(replay, playLabel);
                    Grid.SetColumn(replay, 1);
                    audio.Children.Add(replay);
                    if (item.DurationSec is { } seconds)
                    {
                        var time = Caption(System.TimeSpan.FromSeconds(seconds).ToString(@"m\:ss"), 12, pal.T3);
                        Grid.SetColumn(time, 2);
                        audio.Children.Add(time);
                    }
                }
                var rateLabel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                rateLabel.Children.Add(Caption(speed.ToString("0.0#", CultureInfo.InvariantCulture) + "×", 12.5));
                rateLabel.Children.Add(YYIcons.Make("chevron-down", 10, ThemeHelper.Brush(pal.T2)));
                var rate = Plain(rateLabel, () => { });
                rate.IsEnabled = !playingOriginal;
                var menu = new MenuFlyout();
                foreach (double preset in speeds)
                {
                    var choice = new RadioMenuFlyoutItem
                    {
                        Text = preset.ToString("0.0#", CultureInfo.InvariantCulture) + "×",
                        IsChecked = speed == preset,
                    };
                    choice.Click += (_, _) => { speed = preset; rebuild(); };
                    menu.Items.Add(choice);
                }
                UiTypography.ApplyFlyout(menu);
                rate.Flyout = menu;
                Grid.SetColumn(rate, 3);
                audio.Children.Add(rate);
                footerStack.Children.Add(audio);
            }

            var bar = new Grid { ColumnSpacing = 8 };
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            if (canStepNow)
            {
                var navigation = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
                Button StepButton(bool previous)
                {
                    var target = currentIndex + (previous ? -1 : 1);
                    string label = previous ? L10n.T("上一句") : L10n.T("下一句");
                    var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
                    var arrow = YYIcons.Make(previous ? "chevron-left" : "chevron-right", 11, ThemeHelper.Brush(pal.T2));
                    if (previous) content.Children.Add(arrow);
                    var text = Caption(L10n.IsEnglish ? (previous ? "Prev" : "Next") : label, 12.5);
                    content.Children.Add(text);
                    if (!previous) content.Children.Add(arrow);
                    var step = Plain(content, () => JumpTo(target), 32, 6);
                    step.IsEnabled = target >= 0 && target < items.Count;
                    AutomationProperties.SetName(step, label);
                    ToolTipService.SetToolTip(step, label);
                    navigation.SizeChanged += (_, e) => text.Visibility = e.NewSize.Width < 160 ? Visibility.Collapsed : Visibility.Visible;
                    return step;
                }
                navigation.Children.Add(StepButton(true));
                navigation.Children.Add(StepButton(false));
                bar.Children.Add(navigation);
            }
            bool armed = followUp == ShadowFollowUp.Record;
            string action = recording ? L10n.T("停止跟读") : armed ? L10n.T("取消跟读") :
                listenFirst ? L10n.T("听后跟读") : L10n.T("直接跟读");
            var primary = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            Color actionInk = recording ? buttons.DangerInk : buttons.InkSoft;
            primary.Children.Add(YYIcons.Make(recording || armed ? "stop" : "mic", 14, ThemeHelper.Brush(actionInk)));
            var actionText = Caption(action, 13, actionInk);
            actionText.FontWeight = FontWeights.SemiBold;
            primary.Children.Add(actionText);
            var record = YYChrome.MakeDialogButton(primary, () =>
            {
                if (armed) { StopOriginal(); rebuild(); }
                else if (recording || !listenFirst) _ = ToggleRecordAsync();
                else PlayOriginalAt(speed, ShadowFollowUp.Record);
            }, dark, appTint, kind: recording ? "danger" : "active", horizontalPadding: 16);
            record.MinWidth = 108;
            record.IsEnabled = !starting && !analyzing;
            record.UseSystemFocusVisuals = true;
            AutomationProperties.SetName(record, action);
            Grid.SetColumn(record, 1);
            bar.Children.Add(record);
            var band = YYChrome.MakeDialogCommandBand(dark, bar);
            band.Padding = new Thickness(16, 12, 20, 12);
            footerStack.Children.Add(band);
            Grid.SetRow(footerStack, 3);
            root.Children.Add(footerStack);

            UiTypography.ApplyTree(root);
            root.Loaded += (_, _) =>
            {
                if (!disposed && ReferenceEquals(card.Child, root))
                    (playbackFocus ?? (record.IsEnabled ? record : close)).Focus(FocusState.Programmatic);
            };
            card.Child = root;
            if (playingOriginal || playingMine)
            {
                int current = -1, filled = 0;
                paintProgress = (fraction, seconds) =>
                {
                    int next;
                    if (seconds.HasValue && timed.Length > 0)
                    {
                        int spoken = Array.FindIndex(timed, a => a.Token.T0 <= seconds && seconds < a.Token.T1);
                        next = spoken < 0 ? -1 : cues.FindIndex(cue => cue.Offset < timed[spoken].End && timed[spoken].Start < cue.End);
                    }
                    else
                    {
                        next = cues.FindLastIndex(cue => cue.Start <= fraction);
                        if (next < 0 && cues.Count > 0) next = 0;
                    }
                    if (next != current)
                    {
                        if (current >= 0) cues[current].SetActive(false);
                        if (next >= 0) cues[next].SetActive(true);
                        current = next;
                    }
                    int count = (int)Math.Ceiling(fraction * bars.Count);
                    for (int i = Math.Max(0, Math.Min(count, filled) - 3); i < Math.Min(bars.Count, Math.Max(count, filled) + 4); i++)
                    {
                        double lift = fraction > 0 ? Math.Max(0, 1 - Math.Abs(i - fraction * bars.Count) / 3) * 5 : 0;
                        bars[i].Height = 3 + lift + Math.Abs(Math.Sin(i * 0.41) * 10 + Math.Sin(i * 1.17) * 6);
                    }
                    while (filled < count) bars[filled++].Opacity = 1;
                    while (filled > count) bars[--filled].Opacity = 0.34;
                };
                playbackClock.Start();
            }
        };

        overlay.KeyDown += (_, e) =>
        {
            if (!CanStep() || picking || recording || starting || analyzing) return;
            int delta = e.Key switch
            {
                Windows.System.VirtualKey.Left => -1,
                Windows.System.VirtualKey.Right => 1,
                _ => 0,
            };
            if (delta == 0) return;
            e.Handled = true;
            int target = currentIndex + delta;
            if (target >= 0 && target < items.Count) JumpTo(target);
        };
        rebuild();
        return (overlay, DisposeAll);
    }

    private sealed record ShadowingDrillState(string Word, ShadowingWordInfo? Info, bool Saved);
}

public enum ShadowingPracticeMode { Word, Phrase, Para, Stream }

public sealed record ShadowingPracticeItem(string Id, string Text, double? DurationSec = null, string? Subtitle = null, string? Translation = null);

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
    public required Action<ShadowingPracticeItem, double, bool, Action<bool>> OnPlayOriginal { get; init; }
    public required Func<ShadowingPracticeItem, bool, double?> ReadOriginalProgress { get; init; }
    public required Action OnStopOriginal { get; init; }
    public Func<string, ShadowingWordInfo?>? OnLookupWord { get; init; }
    public Func<string, bool>? IsWordSaved { get; init; }
    public Func<string, ShadowingWordInfo?, string?, bool, bool>? OnToggleVocab { get; init; }
}

public static class ShadowingTextSplitter
{
    // Reports omit punctuation. Walk all tokens in order so a repeated word
    // only gets marked at the occurrence the learner actually missed.
    internal static List<(int Start, int End, ShadowToken Token)> AlignTokens(string text, ShadowingReport? report)
    {
        var ranges = new List<(int, int, ShadowToken)>();
        if (report is null) return ranges;
        int offset = 0;
        foreach (var token in report.Tokens)
        {
            if (token.Expected.Length == 0) continue;
            int i = text.IndexOf(token.Expected, offset, StringComparison.Ordinal);
            if (i < 0) continue;
            offset = i + token.Expected.Length;
            ranges.Add((i, offset, token));
        }
        return ranges;
    }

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
