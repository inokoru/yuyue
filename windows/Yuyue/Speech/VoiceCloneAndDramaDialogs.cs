using System.Collections.Concurrent;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json;
using Windows.Media.Capture;
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Playback;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;
using Windows.System;
using Windows.UI;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Speech;

public static class VoiceCloneAndDramaDialogs
{
    private static readonly HttpClient Http = new() { Timeout = System.TimeSpan.FromSeconds(60) };

    public static readonly (CardStyle Style, string Label, string FileSlug)[] EmotionStyles =
    [
        (CardStyle.Joy, "高兴", "joy"),
        (CardStyle.Anger, "生气", "anger"),
        (CardStyle.Sad, "难过", "sad"),
        (CardStyle.Tense, "紧张", "tense"),
        (CardStyle.Soft, "低声", "soft"),
        (CardStyle.Shout, "喊", "shout"),
    ];

    private static readonly object ClonePreviewGate = new();
    private static readonly object ClonePreviewClaimant = new();
    private static CancellationTokenSource? ActiveClonePreviewCts;
    private static MediaPlayer? ActiveClonePreviewPlayer;

    public static void StopClonePreview()
    {
        CancellationTokenSource? cts;
        MediaPlayer? mp;
        lock (ClonePreviewGate)
        {
            cts = ActiveClonePreviewCts;
            mp = ActiveClonePreviewPlayer;
            ActiveClonePreviewCts = null;
            ActiveClonePreviewPlayer = null;
        }
        try { cts?.Cancel(); } catch { }
        try { mp?.Pause(); } catch { }
    }

    // ---------- 1. Voice Cloning Sheet (1:1 CloneVoiceView.swift: 348px progressive steps) ----------

    public static async Task<VoiceCard?> ShowCloneVoiceDialogAsync(
        Window ownerWindow, XamlRoot xamlRoot, LibraryService library, string? forBookId = null, string? forRoleName = null, string? existingCardId = null)
    {
        bool dark = ThemeHelper.IsDark(xamlRoot.Content is FrameworkElement fe ? fe.ActualTheme : ElementTheme.Light);
        var p = ThemeHelper.Palette(dark);
        var useTint = library.Prefs.Tint;
        var tint = ThemeHelper.TintColors(useTint, dark);
        var kami = dark ? YYPapers.Kaminight : YYPapers.Kami;
        var serifFont = new FontFamily(YYFontFamily.Serif.WindowsFamily());

        VoiceCard? existingCard = !string.IsNullOrWhiteSpace(existingCardId)
            ? library.LiveVoice.GetClonedCards().FirstOrDefault(c => c.Id == existingCardId)
            : null;

        string? bookTitle = null;
        string bookLang = "zh-Hans";
        if (!string.IsNullOrEmpty(forBookId))
        {
            try
            {
                var det = library.GetBookDetail(forBookId);
                bookTitle = det.Summary.Title;
                if (!string.IsNullOrWhiteSpace(det.Summary.Language))
                    bookLang = det.Summary.Language;
            }
            catch { }
        }

        string lang = existingCard is not null
            ? (existingCard.Lang.StartsWith("en", StringComparison.OrdinalIgnoreCase) ? "en" : "zh")
            : (bookLang.StartsWith("en", StringComparison.OrdinalIgnoreCase) ? "en" : "zh");
        string LoadScript(string l)
        {
            try { return library.Core.CardScript(l, CardStyle.Neutral); }
            catch
            {
                return l == "en"
                    ? "The morning light drifted softly across the quiet desk as I opened the book to read."
                    : "春天的风轻轻吹过窗台，翻开书页的声音格外安静，每一句话都带着温度。";
            }
        }

        string LoadNextBookSentence(string l)
        {
            if (!string.IsNullOrEmpty(forBookId))
            {
                try
                {
                    var prog = library.GetProgress(forBookId);
                    uint sec = prog?.Position.Section ?? 0;
                    int nextSent = (int)(prog?.Position.Sentence ?? 0) + 1;
                    var all = library.GetSpokenSentences(forBookId, sec);
                    if (nextSent >= 0 && nextSent < all.Count && all[nextSent].Trim().Length >= 6)
                        return all[nextSent].Trim();
                    var good = all.FirstOrDefault(s => s.Trim().Length >= 8);
                    if (!string.IsNullOrEmpty(good))
                        return good.Trim();
                }
                catch { }
            }
            return l == "en"
                ? "The lamp on the desk was still warm, and outside the rain had just stopped."
                : "窗外的雨不知什么时候停了，屋里只剩下翻书的轻响。";
        }

        string promptScript = LoadScript(lang);
        string transcriptText = promptScript;
        bool consented = existingCard is not null;
        bool importedFile = false;
        string step = "record"; // record | checking | fault | ready | use
        float[]? capturedSamples24k = null;
        CardCheck? latestCheck = null;
        VoiceCard? savedCard = null;
        string cardName = existingCard is not null
            ? existingCard.Name
            : (!string.IsNullOrWhiteSpace(forRoleName) ? forRoleName! : (lang == "en" ? "My Voice" : "我的声音"));
        bool syncElevenLabs = existingCard is not null && library.Prefs.ClonedUseElevenLabs.Contains(existingCard.Id);
        bool previewSynthesizing = false;
        bool previewSounding = false;
        bool savingCard = false;
        string? inlineError = null;

        MediaCapture? capture = null;
        InMemoryRandomAccessStream? recStream = null;
        bool isRecording = false;
        bool stoppingRecording = false;
        bool samplingMeter = false;
        DateTime recStartUtc = DateTime.UtcNow;
        double speechActiveSeconds = 0;
        double silenceSeconds = 0;

        const int BarCount = 28;
        var barLevels = new double[BarCount];
        var barBorders = new Border[BarCount];
        var speakingBarBorders = new Border[3];

        ContentDialog? dlgRef = null;
        var outerRoot = new StackPanel { Spacing = 12, Padding = new Thickness(18, 16, 18, 16) };
        TextBlock? recHintLabel = null;

        var recTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(80) };
        var speakingAnimTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(140) };
        int speakingTick = 0;

        speakingAnimTimer.Tick += (_, _) =>
        {
            speakingTick++;
            bool reduced = YYMotion.IsReducedMotion();
            float[] scales = (previewSounding && !reduced)
                ? [(5f + (speakingTick % 3) * 3f) / 12f, (12f - (speakingTick % 2) * 5f) / 12f, (6f + ((speakingTick + 1) % 3) * 2.5f) / 12f]
                : [0.34f, 0.34f, 0.34f];
            for (int i = 0; i < 3; i++)
            {
                if (speakingBarBorders[i] is not null)
                    YYMotion.AnimateScaleY(speakingBarBorders[i], scales[i], YYDuration.QuickMs, reduced, anchorY: 0.5f);
            }
        };

        async Task StopRecordingAndCheckAsync()
        {
            if (!isRecording || stoppingRecording) return;
            stoppingRecording = true;
            isRecording = false;
            recTimer.Stop();

            byte[]? wavBytes = null;
            try
            {
                if (capture is not null) await capture.StopRecordAsync();
                if (recStream is not null && recStream.Size > 44)
                {
                    recStream.Seek(0);
                    wavBytes = new byte[recStream.Size];
                    await recStream.ReadAsync(wavBytes.AsBuffer(), (uint)wavBytes.Length, InputStreamOptions.None);
                }
            }
            catch { }
            finally
            {
                try { recStream?.Dispose(); } catch { }
                recStream = null;
                try { capture?.Dispose(); } catch { }
                capture = null;
                stoppingRecording = false;
            }

            if (wavBytes is null || wavBytes.Length <= 1024)
            {
                Array.Clear(barLevels);
                RebuildSheet();
                return;
            }

            string tmpWav = System.IO.Path.Combine(System.IO.Path.GetTempPath(), $"yuyue-clone-rec-{Guid.NewGuid():N}.wav");
            try
            {
                await File.WriteAllBytesAsync(tmpWav, wavBytes);
                await EvaluateAudioFileAsync(tmpWav, isImported: false);
            }
            finally
            {
                try { File.Delete(tmpWav); } catch { }
            }
        }

        recTimer.Tick += async (_, _) =>
        {
            if (!isRecording || recStream is null || samplingMeter) return;
            samplingMeter = true;
            double level;
            double dbFs;
            try
            {
                (level, dbFs) = await SampleLatestRmsLevelAsync(recStream);
            }
            finally
            {
                samplingMeter = false;
            }
            if (!isRecording || recStream is null) return;

            double elapsed = (DateTime.UtcNow - recStartUtc).TotalSeconds;

            Array.Copy(barLevels, 1, barLevels, 0, BarCount - 1);
            barLevels[BarCount - 1] = level;
            for (int i = 0; i < BarCount; i++)
            {
                if (barBorders[i] is not null)
                    barBorders[i].Height = Math.Clamp(4.0 + barLevels[i] * 18.0, 4.0, 22.0);
            }

            if (recHintLabel is not null)
            {
                int secInt = (int)elapsed;
                recHintLabel.Text = L10n.T($"正在录音 {secInt / 60}:{secInt % 60:D2} · 朗读后停顿 1.2 秒自动停止");
            }

            if (dbFs > -38.0)
            {
                speechActiveSeconds += 0.08;
                silenceSeconds = 0;
            }
            else if (speechActiveSeconds >= 0.45 && elapsed >= 2.2)
            {
                silenceSeconds += 0.08;
                if (silenceSeconds >= 1.2)
                {
                    await StopRecordingAndCheckAsync();
                    return;
                }
            }

            if (elapsed >= 24.0)
            {
                await StopRecordingAndCheckAsync();
            }
        };

        async Task PlayAuditionPreviewAsync()
        {
            if (capturedSamples24k is null || previewSynthesizing) return;
            previewSynthesizing = true;
            previewSounding = false;
            RebuildSheet();

            try
            {
                AudioPlayer.StopActivePreview();
                StopClonePreview();

                byte[]? wav = CardVoiceEngine.PreviewReferenceWav(capturedSamples24k, 24_000);
                if (wav is not { Length: > 44 })
                {
                    // Fallback: write via Core WAV helper so user can still verify audio clarity
                    string tmpPlay = System.IO.Path.Combine(System.IO.Path.GetTempPath(), $"yuyue-clone-raw-{Guid.NewGuid():N}.wav");
                    try
                    {
                        library.Core.CardWriteWav(tmpPlay, capturedSamples24k, 24_000);
                        if (File.Exists(tmpPlay)) wav = await File.ReadAllBytesAsync(tmpPlay);
                    }
                    finally { try { File.Delete(tmpPlay); } catch { } }
                }

                previewSynthesizing = false;
                if (wav is { Length: > 44 } && dlgRef is not null)
                {
                    previewSounding = true;
                    speakingAnimTimer.Start();
                    RebuildSheet();
                    await PlayWavBytesOnceAsync(wav);
                }
            }
            catch { }
            finally
            {
                previewSynthesizing = false;
                previewSounding = false;
                speakingAnimTimer.Stop();
                if (step == "ready") RebuildSheet();
            }
        }

        async Task EvaluateAudioFileAsync(string audioPath, bool isImported)
        {
            importedFile = isImported;
            step = "checking";
            latestCheck = null;
            RebuildSheet();

            try
            {
                var samples = await Task.Run(() => library.Core.CardDecodeClip(audioPath, 24_000));
                capturedSamples24k = samples;
                string? heard = await WindowsTranscriber.TranscribeAsync(library, audioPath, lang);

                if (isImported)
                {
                    transcriptText = (heard ?? "").Trim();
                    if (string.IsNullOrEmpty(transcriptText))
                    {
                        float approxSecs = samples.Length / 24_000f;
                        latestCheck = new CardCheck(
                            Ok: false,
                            Seconds: approxSecs,
                            SpeechDb: -20f,
                            SnrDb: 25f,
                            ClippedRatio: 0f,
                            Cer: null,
                            Faults: [],
                            Messages: ["请先在上方填写录音对应的原文，再点击「修改文本后重新检测」"]);
                        step = "fault";
                        RebuildSheet();
                        return;
                    }
                }
                else
                {
                    transcriptText = promptScript;
                }

                var chk = await Task.Run(() => library.Core.CardCheck(
                    samples,
                    24_000,
                    transcriptText,
                    isImported ? null : (string.IsNullOrWhiteSpace(heard) ? null : heard.Trim())));
                latestCheck = chk;
                step = chk.Ok ? "ready" : "fault";
                RebuildSheet();

                if (chk.Ok)
                    _ = PlayAuditionPreviewAsync();
            }
            catch
            {
                capturedSamples24k = [];
                latestCheck = new CardCheck(
                    Ok: false,
                    Seconds: 0f,
                    SpeechDb: -60f,
                    SnrDb: 0f,
                    ClippedRatio: 0f,
                    Cer: 1f,
                    Faults: [CardFault.TooShort],
                    Messages: ["无法解析该音频文件，请更换常见的 M4A 或 WAV 音频重试"]);
                step = "fault";
                RebuildSheet();
            }
        }

        void ResetToRecord()
        {
            StopClonePreview();
            AudioPlayer.StopActivePreview();
            speakingAnimTimer.Stop();
            previewSynthesizing = false;
            previewSounding = false;
            capturedSamples24k = null;
            latestCheck = null;
            importedFile = false;
            inlineError = null;
            transcriptText = promptScript;
            Array.Clear(barLevels);
            step = "record";
            RebuildSheet();
        }

        async Task SaveVoiceCardNowAsync()
        {
            if (savingCard || capturedSamples24k is null || capturedSamples24k.Length < 12_000) return;
            string cleanName = cardName.Trim();
            if (string.IsNullOrEmpty(cleanName)) return;
            string cleanTranscript = string.IsNullOrWhiteSpace(transcriptText) ? promptScript : transcriptText.Trim();

            inlineError = null;
            savingCard = true;
            StopClonePreview();
            RebuildSheet();

            var latestExisting = !string.IsNullOrWhiteSpace(existingCardId)
                ? library.LiveVoice.GetClonedCards().FirstOrDefault(c => c.Id == existingCardId) ?? existingCard
                : null;
            string targetCardId = latestExisting?.Id ?? $"cloned.{Guid.NewGuid():D}";
            string stageDir = System.IO.Path.Combine(library.DataDir, "clones", targetCardId);
            Directory.CreateDirectory(stageDir);
            string wavFile = System.IO.Path.Combine(stageDir, "neutral.wav");

            try
            {
                float secs = library.Core.CardWriteWav(wavFile, capturedSamples24k, 24_000);
                CharacterGender gender = latestExisting?.Gender ?? CharacterGender.Unknown;
                try { gender = library.Core.SpeakerVoiceGender(capturedSamples24k, 24_000); } catch { }
                float avgRate = Math.Max(2.5f, cleanTranscript.Length / Math.Max(1.0f, secs));

                var neutralClip = new CardClip(CardStyle.Neutral, "neutral.wav", cleanTranscript, secs);
                CardClip[] mergedClips = latestExisting is not null
                    ? new[] { neutralClip }.Concat(latestExisting.Clips.Where(c => c.Style != CardStyle.Neutral)).ToArray()
                    : [neutralClip];

                var draft = new VoiceCard(
                    Id: targetCardId,
                    Name: cleanName,
                    Gender: gender,
                    Age: latestExisting?.Age ?? CharacterAge.Young,
                    Tags: latestExisting?.Tags is { Length: > 0 } ? latestExisting.Tags : ["克隆"],
                    Lang: lang,
                    Origin: new CardOrigin.Cloned(),
                    Clips: mergedClips,
                    Description: latestExisting?.Description ?? "本机克隆声音",
                    Version: (latestExisting?.Version ?? 0u) + 1u,
                    Narrator: latestExisting?.Narrator ?? true,
                    Rate: avgRate,
                    Embedding: [],
                    Sync: latestExisting?.Sync ?? false);

                savedCard = await Task.Run(() => library.Core.CardSave(null, draft, stageDir));

                if (syncElevenLabs && library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs))
                {
                    string? elId = await UploadElevenLabsCloneAsync(library, cleanName, wavFile);
                    if (!string.IsNullOrEmpty(elId))
                    {
                        library.Prefs.ClonedElevenLabsVoiceIds[savedCard.Id] = elId;
                        library.Prefs.ClonedUseElevenLabs.Add(savedCard.Id);
                        library.SavePrefs();
                    }
                }

                CastScriptWorker.NotifyUpdated(forBookId ?? "");
                App.CurrentApp.BroadcastVoiceChanged();
                savingCard = false;
                if (latestExisting is not null)
                {
                    dlgRef?.Hide();
                    return;
                }
                step = "use";
                RebuildSheet();
            }
            catch (Exception ex)
            {
                savingCard = false;
                inlineError = UserErrorFormatter.Format(ex, "保存声音失败，请检查磁盘空间后重试");
                RebuildSheet();
            }
        }

        Border MakeChoiceCard(string iconName, string titleText, string subText, bool highlight, Action onTap)
        {
            var g = new Grid { ColumnSpacing = 10 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var iconCircle = new Border
            {
                Width = 30,
                Height = 30,
                CornerRadius = new CornerRadius(15),
                Background = ThemeHelper.Brush(highlight ? tint.Soft : p.Inset),
                Child = YYIcons.Make(iconName, 13.5, ThemeHelper.Brush(highlight ? tint.Accent : p.T2)),
                VerticalAlignment = VerticalAlignment.Center,
            };
            g.Children.Add(iconCircle);

            var txtStack = new StackPanel { Spacing = 1.5, VerticalAlignment = VerticalAlignment.Center };
            txtStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = L10n.T(titleText),
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(highlight ? tint.Accent : p.T1),
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            txtStack.Children.Add(new TextBlock
            {
                Text = L10n.T(subText),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            Grid.SetColumn(txtStack, 1);
            g.Children.Add(txtStack);

            var chev = YYIcons.Make("chevron-right", 11, ThemeHelper.Brush(p.T3));
            chev.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(chev, 2);
            g.Children.Add(chev);

            var btn = new Button
            {
                Content = g,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(12, 10, 12, 10),
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(highlight ? tint.Soft : p.Card),
                BorderBrush = ThemeHelper.Brush(highlight ? tint.Edge : p.Line),
                BorderThickness = new Thickness(0.75),
                UseSystemFocusVisuals = false,
            };
            btn.Click += (_, _) => onTap();
            return new Border { Child = btn };
        }

        void RebuildSheet()
        {
            outerRoot.Children.Clear();
            recHintLabel = null;

            // Header row
            var hdr = new Grid { ColumnSpacing = 8, MinHeight = 26 };
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            string hdrTitle = step switch
            {
                "ready" => "试听克隆效果",
                "use" => "已保存",
                _ => existingCard is not null ? "重新录一段" : "克隆一个声音",
            };
            hdr.Children.Add(new TextBlock
            {
                Text = L10n.T(hdrTitle),
                FontSize = 15.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });

            if (step == "record" && !isRecording)
            {
                var langSeg = YYChrome.MakeSegmentedBar(
                    [("zh", "中文"), ("en", "EN")],
                    lang,
                    nextLang =>
                    {
                        lang = nextLang;
                        promptScript = LoadScript(lang);
                        transcriptText = promptScript;
                        if (cardName is "我的声音" or "My Voice")
                            cardName = lang == "en" ? "My Voice" : "我的声音";
                        RebuildSheet();
                    },
                    dark,
                    fontSize: 11,
                    height: 25);
                Grid.SetColumn(langSeg, 1);
                hdr.Children.Add(langSeg);
            }

            if (step == "ready" && latestCheck is { Ok: true } passChk)
            {
                var okBadge = new TextBlock
                {
                    Text = $"✓ {L10n.T("录音合格")} · {passChk.Seconds:0.0} {L10n.T("秒")}",
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(tint.Accent),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(okBadge, 2);
                hdr.Children.Add(okBadge);
            }
            else
            {
                var closeTxtBtn = new Button
                {
                    Content = L10n.T(step == "use" ? "完成" : "取消"),
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Foreground = ThemeHelper.Brush(p.T3),
                    FontSize = 12,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                closeTxtBtn.Click += (_, _) => dlgRef?.Hide();
                Grid.SetColumn(closeTxtBtn, 2);
                hdr.Children.Add(closeTxtBtn);
            }
            outerRoot.Children.Add(hdr);

            if (step == "record")
            {
                // Consent card
                var consentRow = new Grid { ColumnSpacing = 9 };
                consentRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                consentRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var chkBox = new Border
                {
                    Width = 16,
                    Height = 16,
                    CornerRadius = new CornerRadius(5),
                    Margin = new Thickness(0, 2, 0, 0),
                    VerticalAlignment = VerticalAlignment.Top,
                    Background = ThemeHelper.Brush(consented ? tint.Accent : p.Card),
                    BorderBrush = ThemeHelper.Brush(consented ? tint.Accent : p.T3),
                    BorderThickness = new Thickness(consented ? 0 : 1.2),
                    Child = consented ? YYIcons.Make("checkmark", 9.5, ThemeHelper.Brush(Colors.White)) : null,
                };
                consentRow.Children.Add(chkBox);

                var cTextCol = new StackPanel { Spacing = 2 };
                cTextCol.Children.Add(new TextBlock
                {
                    Text = L10n.T("这是我的声音，或者我得到了本人同意"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                });
                if (!consented)
                {
                    cTextCol.Children.Add(new TextBlock
                    {
                        Text = L10n.T("先勾上这一项才能开始录音或导入音频"),
                        FontSize = 10,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                    });
                }
                Grid.SetColumn(cTextCol, 1);
                consentRow.Children.Add(cTextCol);

                var consentBtn = new Button
                {
                    Content = consentRow,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(11, 9, 11, 9),
                    CornerRadius = new CornerRadius(11),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.5),
                    UseSystemFocusVisuals = false,
                };
                consentBtn.Click += (_, _) =>
                {
                    if (isRecording) return;
                    consented = !consented;
                    RebuildSheet();
                };
                outerRoot.Children.Add(consentBtn);

                // Read-only Songti prompt card on warm Kami paper
                var promptStack = new StackPanel { Spacing = 6 };
                var promptTop = new Grid();
                promptTop.Children.Add(new TextBlock
                {
                    Text = L10n.T("请用平常自然的语气念这一句"),
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                });
                promptTop.Children.Add(new TextBlock
                {
                    Text = L10n.T("约 8 秒"),
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    HorizontalAlignment = HorizontalAlignment.Right,
                });
                promptStack.Children.Add(promptTop);
                promptStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = promptScript,
                    FontFamily = serifFont,
                    FontSize = 15,
                    LineHeight = 25,
                    Foreground = ThemeHelper.Brush(kami.Ink),
                    TextWrapping = TextWrapping.Wrap,
                }));

                outerRoot.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(13),
                    Background = ThemeHelper.Brush(kami.Bg),
                    BorderBrush = ThemeHelper.Brush(kami.Line),
                    BorderThickness = new Thickness(0.75),
                    Padding = new Thickness(14, 12, 14, 12),
                    Child = promptStack,
                });

                // Mic button + live 28-bar waveform + 1.2s silence auto-stop
                var recCenter = new StackPanel { Spacing = 9, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 2) };
                var micCircle = new Button
                {
                    Width = 54,
                    Height = 54,
                    MinWidth = 54,
                    MinHeight = 54,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(27),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    IsEnabled = consented,
                    Opacity = consented ? 1.0 : 0.38,
                    Background = ThemeHelper.Brush(isRecording ? Color.FromArgb(24, p.Danger.R, p.Danger.G, p.Danger.B) : tint.Soft),
                    BorderBrush = ThemeHelper.Brush(isRecording ? Color.FromArgb(96, p.Danger.R, p.Danger.G, p.Danger.B) : tint.Edge),
                    BorderThickness = new Thickness(1),
                    UseSystemFocusVisuals = false,
                    Content = isRecording
                        ? (UIElement)new Border { Width = 14, Height = 14, CornerRadius = new CornerRadius(3), Background = ThemeHelper.Brush(p.Danger) }
                        : YYIcons.Make("mic", 20, ThemeHelper.Brush(tint.Accent)),
                };
                micCircle.Click += async (_, _) =>
                {
                    if (!consented) return;
                    if (isRecording)
                    {
                        await StopRecordingAndCheckAsync();
                    }
                    else
                    {
                        try
                        {
                            inlineError = null;
                            AudioPlayer.StopActivePreview();
                            StopClonePreview();
                            App.CurrentApp?.ClaimAudioPlayback(ClonePreviewClaimant, () => _ = StopRecordingAndCheckAsync());

                            capture = new MediaCapture();
                            await capture.InitializeAsync(new MediaCaptureInitializationSettings { StreamingCaptureMode = StreamingCaptureMode.Audio });
                            recStream = new InMemoryRandomAccessStream();
                            var profile = MediaEncodingProfile.CreateWav(AudioEncodingQuality.High);
                            profile.Audio.SampleRate = 24_000;
                            profile.Audio.ChannelCount = 1;
                            profile.Audio.BitsPerSample = 16;
                            await capture.StartRecordToStreamAsync(profile, recStream);

                            Array.Clear(barLevels);
                            speechActiveSeconds = 0;
                            silenceSeconds = 0;
                            isRecording = true;
                            recStartUtc = DateTime.UtcNow;
                            RebuildSheet();
                            recTimer.Start();
                        }
                        catch (Exception ex)
                        {
                            try { recStream?.Dispose(); } catch { }
                            recStream = null;
                            try { capture?.Dispose(); } catch { }
                            capture = null;
                            isRecording = false;
                            inlineError = UserErrorFormatter.Format(ex, "无法打开麦克风，请检查系统麦克风权限");
                            RebuildSheet();
                        }
                    }
                };
                recCenter.Children.Add(micCircle);

                var waveRow = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 3,
                    Height = 22,
                    HorizontalAlignment = HorizontalAlignment.Center,
                };
                for (int i = 0; i < BarCount; i++)
                {
                    var b = new Border
                    {
                        Width = 3,
                        Height = isRecording ? Math.Clamp(4.0 + barLevels[i] * 18.0, 4.0, 22.0) : 4.5,
                        CornerRadius = new CornerRadius(1.5),
                        VerticalAlignment = VerticalAlignment.Center,
                        Background = ThemeHelper.Brush(isRecording ? tint.Accent : p.Line),
                    };
                    barBorders[i] = b;
                    waveRow.Children.Add(b);
                }
                recCenter.Children.Add(waveRow);

                recHintLabel = new TextBlock
                {
                    Text = L10n.T(isRecording ? "正在录音 0:00 · 朗读后停顿 1.2 秒自动停止" : "点击开始录音，朗读后停顿 1.2 秒自动停止"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    HorizontalAlignment = HorizontalAlignment.Center,
                };
                recCenter.Children.Add(recHintLabel);
                outerRoot.Children.Add(recCenter);

                outerRoot.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

                var bottomRow = new Grid();
                bottomRow.Children.Add(new TextBlock
                {
                    Text = L10n.T("不联网，录音只留在这台设备"),
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                var importLink = new Button
                {
                    Content = L10n.T("或者选一段已有的录音"),
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Foreground = ThemeHelper.Brush(tint.Accent),
                    FontSize = 11,
                    IsEnabled = consented && !isRecording,
                    Opacity = consented && !isRecording ? 1.0 : 0.4,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                importLink.Click += async (_, _) =>
                {
                    if (!consented || isRecording) return;
                    string? filePath = await NativePickerHelper.PickSingleFileAsync(ownerWindow, [".wav", ".mp3", ".m4a", ".flac"]);
                    if (string.IsNullOrEmpty(filePath)) return;
                    if (cardName is "我的声音" or "My Voice")
                        cardName = System.IO.Path.GetFileNameWithoutExtension(filePath);
                    await EvaluateAudioFileAsync(filePath, isImported: true);
                };
                bottomRow.Children.Add(importLink);
                outerRoot.Children.Add(bottomRow);
            }
            else if (step == "checking")
            {
                var chkRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
                chkRow.Children.Add(new ProgressRing { Width = 16, Height = 16, IsActive = true });
                chkRow.Children.Add(new TextBlock
                {
                    Text = L10n.T("正在检测录音质量…"),
                    FontSize = 12.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                outerRoot.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.75),
                    Padding = new Thickness(14, 14, 14, 14),
                    Child = chkRow,
                });
            }
            else if (step == "fault" && latestCheck is not null)
            {
                TextBox? impTranscriptBox = null;
                if (importedFile)
                {
                    outerRoot.Children.Add(new TextBlock
                    {
                        Text = L10n.T("录音对应文本"),
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.T3),
                    });
                    impTranscriptBox = new TextBox
                    {
                        AcceptsReturn = true,
                        TextWrapping = TextWrapping.Wrap,
                        Text = YYChrome.NormalizeNewlines(transcriptText),
                        PlaceholderText = L10n.T("把这段录音对应的原话填准，合成更稳"),
                        FontFamily = serifFont,
                        FontSize = 13.5,
                        CornerRadius = new CornerRadius(10),
                        Background = ThemeHelper.Brush(p.Card),
                    };
                    impTranscriptBox.TextChanged += (_, _) => transcriptText = YYChrome.GetNormalizedText(impTranscriptBox);
                    outerRoot.Children.Add(impTranscriptBox);
                }
                else
                {
                    outerRoot.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(12),
                        Background = ThemeHelper.Brush(kami.Bg),
                        BorderBrush = ThemeHelper.Brush(kami.Line),
                        BorderThickness = new Thickness(0.5),
                        Padding = new Thickness(13, 10, 13, 10),
                        Child = L10n.Skip(new TextBlock
                        {
                            Text = promptScript,
                            FontFamily = serifFont,
                            FontSize = 14,
                            LineHeight = 23,
                            Foreground = ThemeHelper.Brush(kami.Ink),
                            TextWrapping = TextWrapping.Wrap,
                        }),
                    });
                }

                var faultStack = new StackPanel { Spacing = 4 };
                string headline = latestCheck.Messages.FirstOrDefault() ?? "这段录音不太清楚，再录一次试试";
                faultStack.Children.Add(new TextBlock
                {
                    Text = L10n.T(headline),
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.Danger),
                    TextWrapping = TextWrapping.Wrap,
                });
                foreach (string detail in FormatFaultLines(latestCheck))
                {
                    faultStack.Children.Add(new TextBlock
                    {
                        Text = detail,
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.T2),
                        TextWrapping = TextWrapping.Wrap,
                    });
                }
                outerRoot.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(Color.FromArgb(20, p.Danger.R, p.Danger.G, p.Danger.B)),
                    BorderBrush = ThemeHelper.Brush(Color.FromArgb(64, p.Danger.R, p.Danger.G, p.Danger.B)),
                    BorderThickness = new Thickness(0.75),
                    Padding = new Thickness(13, 11, 13, 11),
                    Child = faultStack,
                });

                var actRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
                if (importedFile)
                {
                    actRow.Children.Add(YYChrome.MakeDialogButton("修改文本后重新检测", () =>
                    {
                        if (capturedSamples24k is null || string.IsNullOrWhiteSpace(transcriptText)) return;
                        var chk = library.Core.CardCheck(capturedSamples24k, 24_000, transcriptText.Trim(), null);
                        latestCheck = chk;
                        step = chk.Ok ? "ready" : "fault";
                        RebuildSheet();
                        if (chk.Ok) _ = PlayAuditionPreviewAsync();
                    }, dark, useTint, kind: "secondary", height: 30, horizontalPadding: 13));
                }
                actRow.Children.Add(YYChrome.MakeDialogButton("再录一次", ResetToRecord, dark, useTint, kind: "warm", height: 30, horizontalPadding: 14));
                outerRoot.Children.Add(actRow);
            }
            else if (step == "ready")
            {
                // Reference audio audition card
                var prevContent = new StackPanel { Spacing = 6 };
                var prevTop = new Grid();
                string tryCaption = L10n.T("回放刚才的参考录音");
                prevTop.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = tryCaption,
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));

                if (previewSynthesizing)
                {
                    prevTop.Children.Add(new ProgressRing { Width = 13, Height = 13, IsActive = true, HorizontalAlignment = HorizontalAlignment.Right });
                }
                else
                {
                    var bars = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2.5, Height = 13, HorizontalAlignment = HorizontalAlignment.Right };
                    for (int i = 0; i < 3; i++)
                    {
                        var sb = new Border
                        {
                            Width = 2.5,
                            Height = 12,
                            CornerRadius = new CornerRadius(1.25),
                            VerticalAlignment = VerticalAlignment.Center,
                            Background = ThemeHelper.Brush(previewSounding ? tint.Accent : p.T3),
                        };
                        float initScale = previewSounding ? (i == 1 ? 0.92f : 0.50f) : 0.34f;
                        YYMotion.AnimateScaleY(sb, initScale, durationMs: 0, reduced: true, anchorY: 0.5f);
                        speakingBarBorders[i] = sb;
                        bars.Children.Add(sb);
                    }
                    prevTop.Children.Add(bars);
                }
                prevContent.Children.Add(prevTop);

                string previewBodyText = string.IsNullOrWhiteSpace(transcriptText) ? promptScript : transcriptText.Trim();
                prevContent.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = $"“{previewBodyText}”",
                    FontFamily = serifFont,
                    FontSize = 14,
                    LineHeight = 22,
                    MaxLines = 3,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    TextWrapping = TextWrapping.Wrap,
                    Foreground = ThemeHelper.Brush(p.T1),
                }));

                var auditionCardBtn = new Button
                {
                    Content = prevContent,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(13, 11, 13, 11),
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.75),
                    IsEnabled = !previewSynthesizing,
                    UseSystemFocusVisuals = false,
                };
                ToolTipService.SetToolTip(auditionCardBtn, L10n.T("再听一遍"));
                auditionCardBtn.Click += async (_, _) => await PlayAuditionPreviewAsync();
                outerRoot.Children.Add(auditionCardBtn);

                outerRoot.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(p.Inset),
                    Padding = new Thickness(11, 8, 11, 8),
                    Child = new TextBlock
                    {
                        Text = L10n.T("参考声音卡已保存在本机，连接云端克隆服务（如 ElevenLabs）后即可朗读任意正文。"),
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.T2),
                        TextWrapping = TextWrapping.Wrap,
                    },
                });

                // Name input row
                Button? saveBtn = null;
                var nameRow = new Grid { ColumnSpacing = 8 };
                nameRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                nameRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                nameRow.Children.Add(new TextBlock
                {
                    Text = L10n.T("名称"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                var nameInput = L10n.Skip(new TextBox
                {
                    Text = cardName,
                    PlaceholderText = L10n.T("我的声音"),
                    BorderThickness = new Thickness(0),
                    Background = new SolidColorBrush(Colors.Transparent),
                    FontSize = 13,
                    FontWeight = FontWeights.Medium,
                    Padding = new Thickness(2, 4, 2, 4),
                });
                YYChrome.StripTextBoxChrome(nameInput);
                nameInput.TextChanged += (_, _) =>
                {
                    cardName = nameInput.Text;
                    if (saveBtn is not null)
                        saveBtn.IsEnabled = !savingCard && !string.IsNullOrWhiteSpace(cardName);
                };
                Grid.SetColumn(nameInput, 1);
                nameRow.Children.Add(nameInput);

                outerRoot.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.75),
                    Padding = new Thickness(11, 4, 11, 4),
                    Child = nameRow,
                });

                if (library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs))
                {
                    var elRow = new Grid();
                    elRow.Children.Add(new TextBlock
                    {
                        Text = L10n.T("同步备份到 ElevenLabs 云端克隆"),
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.T2),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    var elSw = new ToggleSwitch { IsOn = syncElevenLabs, HorizontalAlignment = HorizontalAlignment.Right, MinWidth = 0, OnContent = "", OffContent = "" };
                    elSw.Toggled += (_, _) => syncElevenLabs = elSw.IsOn;
                    elRow.Children.Add(elSw);
                    outerRoot.Children.Add(elRow);
                }

                var footer = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
                footer.Children.Add(YYChrome.MakeDialogButton("再录一次", ResetToRecord, dark, useTint, kind: "secondary", height: 32, horizontalPadding: 14));
                saveBtn = YYChrome.MakeDialogButton(
                    savingCard ? "保存中…" : (existingCard is not null ? "保存新录音" : "保存这个声音"),
                    () => _ = SaveVoiceCardNowAsync(),
                    dark, useTint, kind: "warm", height: 32, horizontalPadding: 16);
                saveBtn.IsEnabled = !savingCard && !string.IsNullOrWhiteSpace(cardName);
                footer.Children.Add(saveBtn);
                outerRoot.Children.Add(footer);
            }
            else if (step == "use" && savedCard is not null)
            {
                outerRoot.Children.Add(new TextBlock
                {
                    Text = L10n.T("已经存在这台设备上。用在哪？"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T2),
                });

                var cardsCol = new StackPanel { Spacing = 8 };
                if (!string.IsNullOrEmpty(forBookId) && !string.IsNullOrEmpty(forRoleName))
                {
                    cardsCol.Children.Add(MakeChoiceCard("people", $"给「{forRoleName}」配音", "立即设为这个角色的专属声音", highlight: true, () =>
                    {
                        try
                        {
                            var ch = library.Core.CastCharacters(forBookId, null).FirstOrDefault(c => c.Name == forRoleName);
                            if (ch is not null)
                                library.Core.CastEditCharacter(forBookId, new CastEditOp.SetVoice(ch.Id, savedCard.Id));
                            CastScriptWorker.NotifyUpdated(forBookId);
                            App.CurrentApp.BroadcastVoiceChanged();
                        }
                        catch { }
                        dlgRef?.Hide();
                    }));
                }

                cardsCol.Children.Add(MakeChoiceCard("headphones", "全书（旁白）", "设为当前语种默认朗读旁白声音", highlight: string.IsNullOrEmpty(forRoleName), () =>
                {
                    string targetLang = !string.IsNullOrEmpty(forBookId) &&
                                        bookLang.StartsWith(lang == "en" ? "en" : "zh", StringComparison.OrdinalIgnoreCase)
                        ? bookLang
                        : (lang == "en" ? "en" : "zh-Hans");
                    library.Prefs.SetVoiceForLanguage(targetLang, savedCard.Id);
                    if (lang == "en") library.Prefs.VoiceIdEn = savedCard.Id;
                    else library.Prefs.VoiceId = savedCard.Id;
                    library.SavePrefs();
                    App.CurrentApp.BroadcastVoiceChanged();
                    dlgRef?.Hide();
                }));

                if (string.IsNullOrEmpty(forRoleName))
                {
                    cardsCol.Children.Add(MakeChoiceCard("sync-arrows", "跨设备跟着同步", "把这张声音卡随书库一起同步到其他设备", highlight: false, () =>
                    {
                        try
                        {
                            string dir = System.IO.Path.Combine(library.DataDir, "clones", savedCard.Id);
                            Directory.CreateDirectory(dir);
                            savedCard = library.Core.CardSave(null, savedCard with { Sync = true, Version = savedCard.Version + 1 }, dir);
                        }
                        catch { }
                        dlgRef?.Hide();
                    }));
                }

                cardsCol.Children.Add(MakeChoiceCard("bookmark", "暂不处理", "保存在「我的声音」里，随时在换声音里选用", highlight: false, () =>
                {
                    dlgRef?.Hide();
                }));

                outerRoot.Children.Add(cardsCol);
            }

            if (!string.IsNullOrWhiteSpace(inlineError))
            {
                outerRoot.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(Color.FromArgb(20, p.Danger.R, p.Danger.G, p.Danger.B)),
                    BorderBrush = ThemeHelper.Brush(Color.FromArgb(64, p.Danger.R, p.Danger.G, p.Danger.B)),
                    BorderThickness = new Thickness(0.75),
                    Padding = new Thickness(12, 9, 12, 9),
                    Child = L10n.Skip(new TextBlock
                    {
                        Text = inlineError,
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.Danger),
                        TextWrapping = TextWrapping.Wrap,
                    }),
                });
            }

            L10n.ApplyTree(outerRoot);
        }

        RebuildSheet();
        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 348, outerRoot, maxHeight: 680, tint: useTint);
        await dlgRef.ShowSafeAsync(useTint);

        recTimer.Stop();
        speakingAnimTimer.Stop();
        StopClonePreview();
        AudioPlayer.StopActivePreview();
        if (isRecording && capture is not null)
        {
            try { await capture.StopRecordAsync(); } catch { }
        }
        try { recStream?.Dispose(); } catch { }
        try { capture?.Dispose(); } catch { }

        return savedCard;
    }

    internal static List<string> FormatFaultLines(CardCheck check)
    {
        var lines = new List<string>();
        foreach (var fault in check.Faults)
        {
            switch (fault)
            {
                case CardFault.TooShort:
                    lines.Add($"录音仅 {check.Seconds:0.0} 秒 · 请完整朗读上方例句（6–15 秒效果更佳）");
                    break;
                case CardFault.TooLong:
                    lines.Add($"录音时长 {check.Seconds:0.0} 秒 · 建议控制在 15 秒以内");
                    break;
                case CardFault.TooQuiet:
                    lines.Add($"音量偏小 · 请离麦克风近一点再念");
                    break;
                case CardFault.TooLoud:
                    lines.Add($"音量偏大 · 请稍微离麦克风远一点");
                    break;
                case CardFault.Clipped:
                    lines.Add($"音量过大出现破音 · 请稍微离麦克风远一点");
                    break;
                case CardFault.Noisy:
                    lines.Add($"背景噪音偏大 · 建议在更安静的环境录制");
                    break;
                case CardFault.WrongWords:
                    lines.Add($"内容与示例句有出入 · 请照着卡片上的文字清晰朗读");
                    break;
            }
        }
        return lines;
    }

    private static async Task<(double Level, double DbFs)> SampleLatestRmsLevelAsync(InMemoryRandomAccessStream stream)
    {
        try
        {
            ulong size = stream.Size;
            if (size <= 48) return (0, -60.0);
            ulong windowBytes = 3840; // 1920 samples = 80ms @ 24kHz PCM16
            ulong start = size > 44 + windowBytes ? size - windowBytes : 44;
            if ((start & 1UL) != 0) start++;
            uint len = (uint)Math.Min(windowBytes, size - start);
            if (len < 4) return (0, -60.0);

            using var input = stream.GetInputStreamAt(start);
            using var reader = new DataReader(input);
            uint loaded = await reader.LoadAsync(len);
            if (loaded < 4) return (0, -60.0);
            byte[] buf = new byte[loaded];
            reader.ReadBytes(buf);

            int samples = buf.Length / 2;
            double sumSq = 0;
            for (int i = 0; i < samples; i++)
            {
                short s = BitConverter.ToInt16(buf, i * 2);
                double norm = s / 32768.0;
                sumSq += norm * norm;
            }
            double rms = Math.Sqrt(sumSq / Math.Max(1, samples));
            double dbFs = rms > 1e-5 ? 20.0 * Math.Log10(rms) : -60.0;
            return (Math.Clamp((dbFs + 48.0) / 36.0, 0.0, 1.0), dbFs);
        }
        catch
        {
            return (0, -60.0);
        }
    }

    /// <summary>
    /// 1:1 <c>ClonedCardDetailView</c> + <c>StyleClipRecordSheet</c> (<c>CloneVoiceView.swift:762-1206</c>):
    /// rename, re-record base voice, sync toggle, ElevenLabs opt-in toggle, 6 emotional style clips, and confirmed delete.
    /// </summary>
    public static async Task ShowClonedCardDetailDialogAsync(
        Window ownerWindow, XamlRoot xamlRoot, LibraryService library, string cardId, Action? onChanged = null)
    {
        bool dark = ThemeHelper.IsDark(xamlRoot.Content is FrameworkElement fe ? fe.ActualTheme : ElementTheme.Light);
        var p = ThemeHelper.Palette(dark);
        var useTint = library.Prefs.Tint;
        var tint = ThemeHelper.TintColors(useTint, dark);

        var outer = new StackPanel { Spacing = 12, Padding = new Thickness(18, 16, 18, 16) };
        ContentDialog? dlgRef = null;
        bool deleted = false;
        CardStyle? pendingRecordStyle = null;
        bool pendingRename = false;
        bool pendingRerecordBase = false;
        bool pendingDeleteConfirm = false;

        void Rebuild()
        {
            outer.Children.Clear();
            var card = library.LiveVoice.GetClonedCards().FirstOrDefault(c => c.Id == cardId);
            if (card is null)
            {
                outer.Children.Add(YYChrome.MakeDialogHeader("克隆声音详情", null, () => dlgRef?.Hide(), dark));
                outer.Children.Add(new TextBlock { Text = L10n.T("找不到该克隆声音卡。"), Foreground = ThemeHelper.Brush(p.T2) });
                return;
            }

            outer.Children.Add(YYChrome.MakeDialogHeader(card.Name, "克隆声音", () => dlgRef?.Hide(), dark));

            // 1. 6 Emotional Style Clips
            var styleHdr = new Grid();
            styleHdr.Children.Add(new TextBlock { Text = L10n.T("加上语气"), FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
            styleHdr.Children.Add(new TextBlock { Text = L10n.T("可只录几档，没录的用平常语气"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Right });
            outer.Children.Add(styleHdr);

            var stylesStack = new StackPanel { Spacing = 0 };
            for (int idx = 0; idx < EmotionStyles.Length; idx++)
            {
                if (idx > 0)
                    stylesStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

                var (st, lbl, _) = EmotionStyles[idx];
                var existing = card.Clips.FirstOrDefault(c => c.Style == st);
                var rg = new Grid { ColumnSpacing = 8, Padding = new Thickness(4, 7, 4, 7) };
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var meta = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
                meta.Children.Add(new TextBlock { Text = L10n.T(lbl), FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) });
                meta.Children.Add(new TextBlock
                {
                    Text = existing is not null ? $"✓ {existing.Seconds:0.0}s" : L10n.T("未录"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(existing is not null ? tint.Accent : p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                rg.Children.Add(meta);

                if (existing is not null)
                {
                    var playB = YYChrome.MakeDialogButton("▶ 试听", async () =>
                    {
                        try
                        {
                            string? clipPath = library.Core.CardClipPath(null, card.Id, st);
                            if (!string.IsNullOrEmpty(clipPath) && File.Exists(clipPath))
                                await PlayWavBytesOnceAsync(await File.ReadAllBytesAsync(clipPath));
                        }
                        catch { }
                    }, dark, useTint, kind: "secondary", height: 25, horizontalPadding: 10);
                    Grid.SetColumn(playB, 1);
                    rg.Children.Add(playB);
                }

                CardStyle capSt = st;
                var recB = YYChrome.MakeDialogButton(existing is not null ? "重录" : "录制", () =>
                {
                    pendingRecordStyle = capSt;
                    dlgRef?.Hide();
                }, dark, useTint, kind: existing is not null ? "secondary" : "warm", height: 25, horizontalPadding: 11);
                Grid.SetColumn(recB, 2);
                rg.Children.Add(recB);
                stylesStack.Children.Add(rg);
            }

            outer.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.75),
                Padding = new Thickness(10, 2, 10, 2),
                Child = stylesStack,
            });

            // 2. Sync & ElevenLabs toggles
            var optsStack = new StackPanel { Spacing = 0 };
            var syncRow = new Grid { Padding = new Thickness(4, 6, 4, 6) };
            syncRow.Children.Add(new TextBlock { Text = L10n.T("跨设备跟着同步"), FontSize = 12.5, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center });
            var syncSw = new ToggleSwitch { IsOn = card.Sync, HorizontalAlignment = HorizontalAlignment.Right, MinWidth = 0, OnContent = "", OffContent = "" };
            syncSw.Toggled += (_, _) =>
            {
                try
                {
                    string dir = System.IO.Path.Combine(library.DataDir, "clones", card.Id);
                    Directory.CreateDirectory(dir);
                    library.Core.CardSave(null, card with { Sync = syncSw.IsOn, Version = card.Version + 1 }, dir);
                    onChanged?.Invoke();
                }
                catch { }
            };
            syncRow.Children.Add(syncSw);
            optsStack.Children.Add(syncRow);

            if (library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs))
            {
                optsStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });
                var elRow = new Grid { Padding = new Thickness(4, 6, 4, 6) };
                elRow.Children.Add(new TextBlock { Text = L10n.T("优先使用 ElevenLabs 云端朗读"), FontSize = 12.5, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center });
                var elSw = new ToggleSwitch { IsOn = library.Prefs.ClonedUseElevenLabs.Contains(card.Id), HorizontalAlignment = HorizontalAlignment.Right, MinWidth = 0, OnContent = "", OffContent = "" };
                elSw.Toggled += async (_, _) =>
                {
                    if (elSw.IsOn)
                    {
                        if (!library.Prefs.ClonedElevenLabsVoiceIds.ContainsKey(card.Id))
                        {
                            string? neutralPath = library.Core.CardClipPath(null, card.Id, CardStyle.Neutral);
                            if (!string.IsNullOrEmpty(neutralPath) && File.Exists(neutralPath))
                            {
                                string? elId = await UploadElevenLabsCloneAsync(library, card.Name, neutralPath);
                                if (!string.IsNullOrEmpty(elId))
                                    library.Prefs.ClonedElevenLabsVoiceIds[card.Id] = elId;
                            }
                        }
                        library.Prefs.ClonedUseElevenLabs.Add(card.Id);
                    }
                    else
                    {
                        library.Prefs.ClonedUseElevenLabs.Remove(card.Id);
                    }
                    library.SavePrefs();
                    App.CurrentApp.BroadcastVoiceChanged();
                };
                elRow.Children.Add(elSw);
                optsStack.Children.Add(elRow);
            }

            outer.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.75),
                Padding = new Thickness(10, 2, 10, 2),
                Child = optsStack,
            });

            // 3. Footer: Rename + Re-record + Confirmed Delete (1:1 CloneVoiceView.swift:830-850)
            outer.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });
            var footRow = new Grid();
            var leftFoot = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var renameBtn = YYChrome.MakeDialogButton("重命名", () =>
            {
                pendingRename = true;
                dlgRef?.Hide();
            }, dark, useTint, kind: "secondary", height: 30, horizontalPadding: 14);
            leftFoot.Children.Add(renameBtn);

            var rerecordBtn = YYChrome.MakeDialogButton("重新录一段", () =>
            {
                pendingRerecordBase = true;
                dlgRef?.Hide();
            }, dark, useTint, kind: "secondary", height: 30, horizontalPadding: 14);
            leftFoot.Children.Add(rerecordBtn);
            footRow.Children.Add(leftFoot);

            Color dangerBg = dark ? Color.FromArgb(36, 229, 128, 111) : Color.FromArgb(22, 194, 71, 58);
            var delBtn = new Button
            {
                Height = 30,
                MinHeight = 30,
                Padding = new Thickness(14, 0, 14, 0),
                CornerRadius = new CornerRadius(15),
                Background = ThemeHelper.Brush(dangerBg),
                BorderBrush = ThemeHelper.Brush(Color.FromArgb(56, p.Danger.R, p.Danger.G, p.Danger.B)),
                BorderThickness = new Thickness(0.75),
                HorizontalAlignment = HorizontalAlignment.Right,
                UseSystemFocusVisuals = false,
                Content = new TextBlock { Text = L10n.T("删除"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.Danger) },
            };
            delBtn.Click += (_, _) =>
            {
                pendingDeleteConfirm = true;
                dlgRef?.Hide();
            };
            footRow.Children.Add(delBtn);
            outer.Children.Add(footRow);

            L10n.ApplyTree(outer);
        }

        while (!deleted)
        {
            pendingRecordStyle = null;
            pendingRename = false;
            pendingRerecordBase = false;
            pendingDeleteConfirm = false;
            Rebuild();

            var scroll = new ScrollViewer { MaxHeight = 560, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = outer };
            dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 380, scroll, maxHeight: 620, tint: useTint);
            await dlgRef.ShowSafeAsync(useTint);
            scroll.Content = null;
            StopClonePreview();
            AudioPlayer.StopActivePreview();

            var latestCard = library.LiveVoice.GetClonedCards().FirstOrDefault(c => c.Id == cardId);
            if (latestCard is null) break;

            if (pendingRerecordBase)
            {
                var updated = await ShowCloneVoiceDialogAsync(ownerWindow, xamlRoot, library, existingCardId: latestCard.Id);
                if (updated is not null) onChanged?.Invoke();
                continue;
            }

            if (pendingRename)
            {
                string? nextName = await YYChrome.ShowPromptAsync(
                    xamlRoot, dark, "重命名", placeholder: "名称", initialText: latestCard.Name, confirmText: "保存", tint: useTint);
                if (!string.IsNullOrWhiteSpace(nextName) && nextName.Trim() != latestCard.Name)
                {
                    try
                    {
                        string dir = System.IO.Path.Combine(library.DataDir, "clones", latestCard.Id);
                        Directory.CreateDirectory(dir);
                        library.Core.CardSave(null, latestCard with { Name = nextName.Trim(), Version = latestCard.Version + 1 }, dir);
                        App.CurrentApp.BroadcastVoiceChanged();
                        onChanged?.Invoke();
                    }
                    catch { }
                }
                continue;
            }

            if (pendingDeleteConfirm)
            {
                bool confirmed = await YYChrome.ShowConfirmAsync(
                    xamlRoot,
                    dark,
                    $"删除「{latestCard.Name}」？",
                    "本机保存的参考录音将一并删除。",
                    confirmText: "删除",
                    cancelText: "取消",
                    destructive: true,
                    tint: useTint);
                if (confirmed)
                {
                    DeleteClonedCard(library, latestCard.Id);
                    deleted = true;
                    onChanged?.Invoke();
                    break;
                }
                continue;
            }

            if (pendingRecordStyle is CardStyle targetStyle)
            {
                await ShowRecordStyleClipDialogAsync(ownerWindow, xamlRoot, library, cardId, targetStyle);
                onChanged?.Invoke();
                continue;
            }
            break;
        }
    }

    private static async Task ShowRecordStyleClipDialogAsync(
        Window ownerWindow, XamlRoot xamlRoot, LibraryService library, string cardId, CardStyle style)
    {
        var card = library.LiveVoice.GetClonedCards().FirstOrDefault(c => c.Id == cardId);
        if (card is null) return;

        bool dark = ThemeHelper.IsDark(xamlRoot.Content is FrameworkElement fe ? fe.ActualTheme : ElementTheme.Light);
        var p = ThemeHelper.Palette(dark);
        var useTint = library.Prefs.Tint;
        var tint = ThemeHelper.TintColors(useTint, dark);
        var kami = dark ? YYPapers.Kaminight : YYPapers.Kami;
        var serifFont = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        bool zh = !card.Lang.StartsWith("en", StringComparison.OrdinalIgnoreCase);

        string styleName = EmotionStyles.FirstOrDefault(x => x.Style == style).Label ?? style.ToString();
        string slug = EmotionStyles.FirstOrDefault(x => x.Style == style).FileSlug ?? style.ToString().ToLowerInvariant();
        string instruction = "";
        string script = "";
        try { instruction = library.Core.CardStyleInstruction(style, zh); } catch { }
        try { script = library.Core.CardScript(card.Lang, style); } catch { script = "请用对应情绪清晰朗读 6 到 12 秒。"; }

        float[]? samples24k = null;
        CardCheck? chk = null;
        string transcript = script;
        bool imported = false;
        bool committed = false;

        MediaCapture? capture = null;
        InMemoryRandomAccessStream? stream = null;
        bool recording = false;
        bool stopping = false;
        bool samplingStyleMeter = false;
        string? styleMicError = null;
        DateTime recStartUtc = DateTime.UtcNow;
        double speechSec = 0, silenceSec = 0;

        const int BarCount = 28;
        var barLevels = new double[BarCount];
        var barBorders = new Border[BarCount];
        TextBlock? recHint = null;
        ContentDialog? dlgRef = null;

        var recTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(80) };
        var outer = new StackPanel { Spacing = 12, Padding = new Thickness(18, 16, 18, 16) };

        async Task StopStyleRecAsync()
        {
            if (!recording || stopping) return;
            stopping = true;
            recording = false;
            recTimer.Stop();

            byte[]? bytes = null;
            try
            {
                if (capture is not null) await capture.StopRecordAsync();
                if (stream is not null && stream.Size > 44)
                {
                    stream.Seek(0);
                    bytes = new byte[stream.Size];
                    await stream.ReadAsync(bytes.AsBuffer(), (uint)bytes.Length, InputStreamOptions.None);
                }
            }
            catch { }
            finally
            {
                try { stream?.Dispose(); } catch { }
                stream = null;
                try { capture?.Dispose(); } catch { }
                capture = null;
                stopping = false;
            }

            if (bytes is { Length: > 1024 })
            {
                string tmp = System.IO.Path.Combine(System.IO.Path.GetTempPath(), $"yuyue-style-{Guid.NewGuid():N}.wav");
                try
                {
                    await File.WriteAllBytesAsync(tmp, bytes);
                    imported = false;
                    transcript = script;
                    samples24k = await Task.Run(() => library.Core.CardDecodeClip(tmp, 24_000));
                    string? heard = await WindowsTranscriber.TranscribeAsync(library, tmp, card.Lang);
                    chk = await Task.Run(() => library.Core.CardCheck(
                        samples24k, 24_000, transcript, string.IsNullOrWhiteSpace(heard) ? null : heard.Trim()));
                }
                catch
                {
                    chk = new CardCheck(false, 0, -60, 0, 0, 1, [CardFault.TooShort], ["处理录音失败，请重试"]);
                }
                finally { try { File.Delete(tmp); } catch { } }
            }
            Rebuild();
        }

        recTimer.Tick += async (_, _) =>
        {
            if (!recording || stream is null || samplingStyleMeter) return;
            samplingStyleMeter = true;
            double lvl;
            double dbFs;
            try
            {
                (lvl, dbFs) = await SampleLatestRmsLevelAsync(stream);
            }
            finally
            {
                samplingStyleMeter = false;
            }
            if (!recording || stream is null) return;
            double elapsed = (DateTime.UtcNow - recStartUtc).TotalSeconds;
            Array.Copy(barLevels, 1, barLevels, 0, BarCount - 1);
            barLevels[BarCount - 1] = lvl;
            for (int i = 0; i < BarCount; i++)
                if (barBorders[i] is not null) barBorders[i].Height = Math.Clamp(4.0 + barLevels[i] * 18.0, 4.0, 22.0);
            if (recHint is not null)
                recHint.Text = L10n.T($"正在录音 {(int)elapsed / 60}:{(int)elapsed % 60:D2} · 念完停顿 1.2 秒自动停");

            if (dbFs > -38.0) { speechSec += 0.08; silenceSec = 0; }
            else if (speechSec >= 0.4 && elapsed >= 2.0)
            {
                silenceSec += 0.08;
                if (silenceSec >= 1.2) { await StopStyleRecAsync(); return; }
            }
            if (elapsed >= 22.0) await StopStyleRecAsync();
        };

        void Rebuild()
        {
            outer.Children.Clear();
            recHint = null;
            outer.Children.Add(YYChrome.MakeDialogHeader($"录制「{styleName}」", instruction, () => dlgRef?.Hide(), dark));

            if (imported)
            {
                var tBox = new TextBox
                {
                    AcceptsReturn = true,
                    TextWrapping = TextWrapping.Wrap,
                    Header = L10n.T("录音对应文本"),
                    Text = YYChrome.NormalizeNewlines(transcript),
                    FontFamily = serifFont,
                    FontSize = 13.5,
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(p.Card),
                };
                tBox.TextChanged += (_, _) =>
                {
                    transcript = YYChrome.GetNormalizedText(tBox);
                    if (samples24k is { Length: >= 12_000 } && !string.IsNullOrWhiteSpace(transcript))
                    {
                        try { chk = library.Core.CardCheck(samples24k, 24_000, transcript.Trim(), null); } catch { }
                    }
                };
                outer.Children.Add(tBox);
            }
            else
            {
                outer.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(kami.Bg),
                    BorderBrush = ThemeHelper.Brush(kami.Line),
                    BorderThickness = new Thickness(0.75),
                    Padding = new Thickness(14, 12, 14, 12),
                    Child = L10n.Skip(new TextBlock
                    {
                        Text = script,
                        FontFamily = serifFont,
                        FontSize = 14.5,
                        LineHeight = 24,
                        Foreground = ThemeHelper.Brush(kami.Ink),
                        TextWrapping = TextWrapping.Wrap,
                    }),
                });
            }

            var recCenter = new StackPanel { Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 4, 0, 2) };
            var micBtn = new Button
            {
                Width = 50,
                Height = 50,
                MinWidth = 50,
                MinHeight = 50,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(25),
                HorizontalAlignment = HorizontalAlignment.Center,
                Background = ThemeHelper.Brush(recording ? Color.FromArgb(24, p.Danger.R, p.Danger.G, p.Danger.B) : tint.Soft),
                BorderBrush = ThemeHelper.Brush(recording ? Color.FromArgb(96, p.Danger.R, p.Danger.G, p.Danger.B) : tint.Edge),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = recording
                    ? (UIElement)new Border { Width = 13, Height = 13, CornerRadius = new CornerRadius(3), Background = ThemeHelper.Brush(p.Danger) }
                    : YYIcons.Make("mic", 18, ThemeHelper.Brush(tint.Accent)),
            };
            micBtn.Click += async (_, _) =>
            {
                if (recording)
                {
                    await StopStyleRecAsync();
                }
                else
                {
                    try
                    {
                        styleMicError = null;
                        AudioPlayer.StopActivePreview();
                        StopClonePreview();
                        App.CurrentApp?.ClaimAudioPlayback(ClonePreviewClaimant, () => _ = StopStyleRecAsync());
                        capture = new MediaCapture();
                        await capture.InitializeAsync(new MediaCaptureInitializationSettings { StreamingCaptureMode = StreamingCaptureMode.Audio });
                        stream = new InMemoryRandomAccessStream();
                        var prof = MediaEncodingProfile.CreateWav(AudioEncodingQuality.High);
                        prof.Audio.SampleRate = 24_000; prof.Audio.ChannelCount = 1; prof.Audio.BitsPerSample = 16;
                        await capture.StartRecordToStreamAsync(prof, stream);
                        Array.Clear(barLevels);
                        speechSec = 0; silenceSec = 0;
                        recording = true;
                        recStartUtc = DateTime.UtcNow;
                        Rebuild();
                        recTimer.Start();
                    }
                    catch (Exception ex)
                    {
                        try { stream?.Dispose(); } catch { }
                        stream = null;
                        try { capture?.Dispose(); } catch { }
                        capture = null;
                        recording = false;
                        styleMicError = UserErrorFormatter.Format(ex, "无法打开麦克风，请检查系统麦克风权限");
                        Rebuild();
                    }
                }
            };
            recCenter.Children.Add(micBtn);

            var waveRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, Height = 20, HorizontalAlignment = HorizontalAlignment.Center };
            for (int i = 0; i < BarCount; i++)
            {
                var b = new Border
                {
                    Width = 3,
                    Height = recording ? Math.Clamp(4.0 + barLevels[i] * 18.0, 4.0, 22.0) : 4.5,
                    CornerRadius = new CornerRadius(1.5),
                    VerticalAlignment = VerticalAlignment.Center,
                    Background = ThemeHelper.Brush(recording ? tint.Accent : p.Line),
                };
                barBorders[i] = b;
                waveRow.Children.Add(b);
            }
            recCenter.Children.Add(waveRow);

            recHint = new TextBlock
            {
                Text = L10n.T(recording ? "正在录音 0:00 · 朗读后停顿 1.2 秒自动停止" : "点击开始录音，朗读后停顿 1.2 秒自动停止"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T2),
                HorizontalAlignment = HorizontalAlignment.Center,
            };
            recCenter.Children.Add(recHint);
            outer.Children.Add(recCenter);

            if (!string.IsNullOrWhiteSpace(styleMicError))
            {
                outer.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(Color.FromArgb(20, p.Danger.R, p.Danger.G, p.Danger.B)),
                    Padding = new Thickness(12, 8, 12, 8),
                    Child = L10n.Skip(new TextBlock
                    {
                        Text = styleMicError,
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.Danger),
                        TextWrapping = TextWrapping.Wrap,
                    }),
                });
            }
            else if (chk is not null)
            {
                outer.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(Color.FromArgb(20, (chk.Ok ? p.Ok : p.Danger).R, (chk.Ok ? p.Ok : p.Danger).G, (chk.Ok ? p.Ok : p.Danger).B)),
                    Padding = new Thickness(12, 8, 12, 8),
                    Child = new TextBlock
                    {
                        Text = chk.Ok
                            ? $"✓ {L10n.T("情绪样本合格")}（{chk.Seconds:0.0}s · {chk.SnrDb:0} dB）"
                            : "✕ " + (chk.Messages.FirstOrDefault() ?? string.Join("；", FormatFaultLines(chk))),
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(chk.Ok ? p.Ok : p.Danger),
                        TextWrapping = TextWrapping.Wrap,
                    },
                });
            }

            var foot = new Grid();
            var impLink = new Button
            {
                Content = L10n.T("或者选一段已有的录音"),
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Foreground = ThemeHelper.Brush(tint.Accent),
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center,
            };
            impLink.Click += async (_, _) =>
            {
                if (recording) return;
                string? filePath = await NativePickerHelper.PickSingleFileAsync(ownerWindow, [".wav", ".mp3", ".m4a", ".flac"]);
                if (string.IsNullOrEmpty(filePath)) return;
                try
                {
                    samples24k = await Task.Run(() => library.Core.CardDecodeClip(filePath, 24_000));
                    string? heard = await WindowsTranscriber.TranscribeAsync(library, filePath, card.Lang);
                    imported = true;
                    if (!string.IsNullOrWhiteSpace(heard)) transcript = heard.Trim();
                    chk = await Task.Run(() => library.Core.CardCheck(samples24k, 24_000, transcript.Trim(), null));
                }
                catch
                {
                    chk = new CardCheck(false, 0, -60, 0, 0, 1, [CardFault.TooShort], ["解码音频失败"]);
                }
                Rebuild();
            };
            foot.Children.Add(impLink);

            var saveBtn = YYChrome.MakeDialogButton("保存情绪样本", () =>
            {
                if (chk is { Ok: true })
                {
                    committed = true;
                    dlgRef?.Hide();
                }
            }, dark, useTint, kind: "warm", height: 30, horizontalPadding: 14);
            saveBtn.HorizontalAlignment = HorizontalAlignment.Right;
            saveBtn.IsEnabled = chk is { Ok: true };
            foot.Children.Add(saveBtn);
            outer.Children.Add(foot);

            L10n.ApplyTree(outer);
        }

        Rebuild();
        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 348, outer, maxHeight: 620, tint: useTint);
        await dlgRef.ShowSafeAsync(useTint);

        recTimer.Stop();
        if (recording && capture is not null) { try { await capture.StopRecordAsync(); } catch { } }
        try { stream?.Dispose(); } catch { }
        try { capture?.Dispose(); } catch { }

        if (!committed || samples24k is null || chk is not { Ok: true }) return;

        try
        {
            string stageDir = System.IO.Path.Combine(library.DataDir, "clones", card.Id);
            Directory.CreateDirectory(stageDir);
            string fileName = $"{slug}.wav";
            float secs = library.Core.CardWriteWav(System.IO.Path.Combine(stageDir, fileName), samples24k, 24_000);
            var updatedClips = card.Clips.Where(c => c.Style != style)
                .Append(new CardClip(style, fileName, transcript.Trim(), secs))
                .ToArray();
            await Task.Run(() => library.Core.CardSave(null, card with { Clips = updatedClips, Version = card.Version + 1 }, stageDir));
            App.CurrentApp.BroadcastVoiceChanged();
        }
        catch { }
    }

    public static void DeleteClonedCard(LibraryService library, string cardId)
    {
        try { library.Core.CardDelete(null, cardId); } catch { }
        try
        {
            string dir = System.IO.Path.Combine(library.DataDir, "clones", cardId);
            if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
        }
        catch { }
        library.Prefs.ClonedElevenLabsVoiceIds.Remove(cardId);
        library.Prefs.ClonedUseElevenLabs.Remove(cardId);
        if (CastScriptWorker.NormalizeVoiceId(library.Prefs.VoiceId) == cardId) library.Prefs.VoiceId = "";
        if (CastScriptWorker.NormalizeVoiceId(library.Prefs.VoiceIdEn) == cardId) library.Prefs.VoiceIdEn = "";
        library.SavePrefs();
        App.CurrentApp.BroadcastVoiceChanged();
    }

    private static async Task<string?> UploadElevenLabsCloneAsync(LibraryService library, string cardName, string wavFile)
    {
        try
        {
            string elKey = library.Secrets.Get("tts.elevenlabs.key").Trim();
            if (string.IsNullOrEmpty(elKey)) return null;
            using var form = new MultipartFormDataContent();
            form.Add(new StringContent($"语阅 · {cardName}"), "name");
            form.Add(new StringContent("true"), "remove_background_noise");
            var filePart = new ByteArrayContent(await File.ReadAllBytesAsync(wavFile));
            filePart.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
            form.Add(filePart, "files", "neutral.wav");

            using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.elevenlabs.io/v1/voices/add") { Content = form };
            req.Headers.Add("xi-api-key", elKey);
            using var resp = await Http.SendAsync(req);
            if (!resp.IsSuccessStatusCode) return null;
            using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync());
            return doc.RootElement.TryGetProperty("voice_id", out var vp) ? vp.GetString() : null;
        }
        catch { return null; }
    }

    internal static async Task PlayWavBytesOnceAsync(byte[] wav, double playbackRate = 1.0)
    {
        StopClonePreview();
        AudioPlayer.StopActivePreview();

        var cts = new CancellationTokenSource();
        var mem = new InMemoryRandomAccessStream();
        MediaSource? src = null;
        MediaPlayer? mp = null;

        try
        {
            await mem.WriteAsync(wav.AsBuffer());
            mem.Seek(0);
            src = MediaSource.CreateFromStream(mem, "audio/wav");
            mp = new MediaPlayer { AutoPlay = false };

            lock (ClonePreviewGate)
            {
                ActiveClonePreviewCts = cts;
                ActiveClonePreviewPlayer = mp;
            }
            try { App.CurrentApp?.ClaimAudioPlayback(ClonePreviewClaimant, StopClonePreview); } catch { }

            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            mp.MediaEnded += (_, _) => done.TrySetResult();
            mp.MediaFailed += (_, _) => done.TrySetResult();
            using var reg = cts.Token.Register(() => done.TrySetResult());

            mp.Source = src;
            if (Math.Abs(playbackRate - 1.0) > 0.005)
                try { mp.PlaybackSession.PlaybackRate = Math.Clamp(playbackRate, 0.5, 3.0); } catch { }
            mp.Play();
            await Task.WhenAny(done.Task, Task.Delay(15_000, cts.Token));
        }
        catch (OperationCanceledException) { }
        finally
        {
            lock (ClonePreviewGate)
            {
                if (ReferenceEquals(ActiveClonePreviewPlayer, mp))
                {
                    ActiveClonePreviewPlayer = null;
                    ActiveClonePreviewCts = null;
                }
            }
            try { mp?.Pause(); if (mp is not null) mp.Source = null; } catch { }
            try { src?.Dispose(); } catch { }
            try { mp?.Dispose(); } catch { }
            try { mem.Dispose(); } catch { }
            try { cts.Dispose(); } catch { }
        }
    }

    // ---------- 2. Minimal Character Picker & Merge Dialogs (New Cast Engine) ----------

    public static async Task<CastLinePick?> ShowNewOrPickCharacterDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        string bookId,
        uint section)
    {
        bool dark = ThemeHelper.IsDark(library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        CastCharacter[] allChars;
        try { allChars = library.Core.CastCharacters(bookId, section); }
        catch { allChars = []; }

        CastLinePick? result = null;
        ContentDialog? dlg = null;

        var searchBox = new TextBox
        {
            PlaceholderText = L10n.T("搜索角色名，或直接输入新名字"),
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        var genderSeg = new ComboBox
        {
            ItemsSource = new[] { L10n.T("性别：未知"), L10n.T("男"), L10n.T("女") },
            SelectedIndex = 0,
            MinWidth = 104,
        };
        var createBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            Content = L10n.T("新建"),
            Visibility = Visibility.Collapsed,
        };
        var createRow = new Grid { ColumnSpacing = 8, Visibility = Visibility.Collapsed };
        createRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        createRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(genderSeg, 0);
        Grid.SetColumn(createBtn, 1);
        createRow.Children.Add(genderSeg);
        createRow.Children.Add(createBtn);

        var listHost = new StackPanel { Spacing = 4 };
        var scroller = new ScrollViewer { MaxHeight = 280, Content = listHost };

        void Rebuild()
        {
            listHost.Children.Clear();
            string q = searchBox.Text.Trim();
            createRow.Visibility = string.IsNullOrEmpty(q) ? Visibility.Collapsed : Visibility.Visible;
            createBtn.Visibility = string.IsNullOrEmpty(q) ? Visibility.Collapsed : Visibility.Visible;
            createBtn.Content = L10n.T("新建") + $"「{q}」";

            var matches = string.IsNullOrEmpty(q)
                ? allChars
                : allChars.Where(c =>
                    c.Name.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || c.Aliases.Any(a => a.Contains(q, StringComparison.OrdinalIgnoreCase))).ToArray();

            foreach (var ch in matches)
            {
                string cid = ch.Id;
                var rowBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(10, 7, 10, 7),
                    Content = new Grid
                    {
                        ColumnDefinitions =
                        {
                            new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) },
                            new ColumnDefinition { Width = GridLength.Auto },
                        },
                        Children =
                        {
                            new TextBlock { Text = ch.Name, FontSize = 13, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center },
                        },
                    },
                };
                var countTb = new TextBlock { Text = $"{ch.LinesSoFar} 句", FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(countTb, 1);
                ((Grid)rowBtn.Content).Children.Add(countTb);
                rowBtn.Click += (_, _) =>
                {
                    result = new CastLinePick.Character(cid);
                    dlg?.Hide();
                };
                listHost.Children.Add(rowBtn);
            }
        }

        createBtn.Click += (_, _) =>
        {
            string q = searchBox.Text.Trim();
            if (string.IsNullOrEmpty(q)) return;
            CharacterGender g = genderSeg.SelectedIndex switch
            {
                1 => CharacterGender.M,
                2 => CharacterGender.F,
                _ => CharacterGender.Unknown,
            };
            result = new CastLinePick.NewCharacter(q, g);
            dlg?.Hide();
        };
        searchBox.TextChanged += (_, _) => Rebuild();
        Rebuild();

        var root = new StackPanel { Spacing = 10, Width = 340 };
        root.Children.Add(YYChrome.MakeDialogHeader("指定说话人", null, () => dlg?.Hide(), dark));
        root.Children.Add(searchBox);
        root.Children.Add(createRow);
        root.Children.Add(scroller);

        dlg = YYChrome.CreateFluentDialog(xamlRoot, dark, root, maxWidth: 380, tint: library.Prefs.Tint);
        await dlg.ShowAsync();
        return result;
    }

    public static async Task<string?> ShowMergeCharacterDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        CastCharacter source,
        IEnumerable<CastCharacter> candidates)
    {
        bool dark = ThemeHelper.IsDark(library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        string? targetId = null;
        ContentDialog? dlg = null;

        var listHost = new StackPanel { Spacing = 4 };
        foreach (var dst in candidates)
        {
            string did = dst.Id;
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(10, 7, 10, 7),
                Content = $"{dst.Name}（{dst.LinesSoFar} 句）",
            };
            btn.Click += (_, _) => { targetId = did; dlg?.Hide(); };
            listHost.Children.Add(btn);
        }

        var root = new StackPanel { Spacing = 10, Width = 320 };
        root.Children.Add(YYChrome.MakeDialogHeader($"将「{source.Name}」合并到…", null, () => dlg?.Hide(), dark));
        root.Children.Add(new ScrollViewer { MaxHeight = 280, Content = listHost });

        dlg = YYChrome.CreateFluentDialog(xamlRoot, dark, root, maxWidth: 360, tint: library.Prefs.Tint);
        await dlg.ShowAsync();
        return targetId;
    }
}
