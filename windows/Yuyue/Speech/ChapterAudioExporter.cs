using System.Buffers.Binary;
using System.Text;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Speech;

public enum ChapterExportContent
{
    AudioAndLrc,
    AudioOnly,
    LrcOnly,
}

/// <summary>
/// Exports the current book chapter's text-to-speech narration and/or synchronized <c>.lrc</c>
/// subtitle file into a user-selected directory (#208).
/// Uses UniFFI <see cref="YuyueCoreMethods.StripMp3MetadataAndDuration"/> for MP3-native cloud
/// voices (such as Edge TTS) and exact PCM stitching for WAV/offline/system voices, formatting
/// the <c>.lrc</c> track via <see cref="YuyueCoreMethods.FormatLrc"/>.
/// </summary>
public static class ChapterAudioExporter
{
    public sealed record ChapterExportResult(
        string? AudioPath,
        string? LrcPath,
        ChapterExportContent Content,
        int SentenceCount,
        ulong TotalDurationMs);

    public static string SanitizeFileName(string? raw, string fallback = "chapter")
    {
        string s = (raw ?? "").Trim();
        if (string.IsNullOrEmpty(s)) return fallback;
        char[] invalid = Path.GetInvalidFileNameChars();
        var sb = new StringBuilder(s.Length);
        bool prevSpace = false;
        foreach (char ch in s)
        {
            if (char.IsControl(ch) || Array.IndexOf(invalid, ch) >= 0)
            {
                if (!prevSpace) { sb.Append(' '); prevSpace = true; }
                continue;
            }
            if (char.IsWhiteSpace(ch))
            {
                if (!prevSpace) { sb.Append(' '); prevSpace = true; }
                continue;
            }
            sb.Append(ch);
            prevSpace = false;
        }
        string clean = sb.ToString().Trim().TrimEnd('.');
        if (clean.Length > 80) clean = clean[..80].Trim();
        return string.IsNullOrEmpty(clean) ? fallback : clean;
    }

    internal static byte[] EncodePcm16MonoWav(IReadOnlyList<short> samples, uint sampleRate)
    {
        uint rate = sampleRate > 0 ? sampleRate : 24_000u;
        int dataBytes = samples.Count * 2;
        byte[] wav = new byte[44 + dataBytes];
        Encoding.ASCII.GetBytes("RIFF").CopyTo(wav, 0);
        BinaryPrimitives.WriteInt32LittleEndian(wav.AsSpan(4), 36 + dataBytes);
        Encoding.ASCII.GetBytes("WAVE").CopyTo(wav, 8);
        Encoding.ASCII.GetBytes("fmt ").CopyTo(wav, 12);
        BinaryPrimitives.WriteInt32LittleEndian(wav.AsSpan(16), 16);
        BinaryPrimitives.WriteInt16LittleEndian(wav.AsSpan(20), 1); // PCM
        BinaryPrimitives.WriteInt16LittleEndian(wav.AsSpan(22), 1); // mono
        BinaryPrimitives.WriteInt32LittleEndian(wav.AsSpan(24), (int)rate);
        BinaryPrimitives.WriteInt32LittleEndian(wav.AsSpan(28), (int)(rate * 2));
        BinaryPrimitives.WriteInt16LittleEndian(wav.AsSpan(32), 2);
        BinaryPrimitives.WriteInt16LittleEndian(wav.AsSpan(34), 16);
        Encoding.ASCII.GetBytes("data").CopyTo(wav, 36);
        BinaryPrimitives.WriteInt32LittleEndian(wav.AsSpan(40), dataBytes);
        for (int i = 0; i < samples.Count; i++)
            BinaryPrimitives.WriteInt16LittleEndian(wav.AsSpan(44 + i * 2), samples[i]);
        return wav;
    }

    private static short[] ResampleLinear(short[] src, uint srcRate, uint dstRate)
    {
        if (src.Length == 0 || srcRate == dstRate || srcRate == 0 || dstRate == 0)
            return src;
        int dstLen = Math.Max(1, (int)Math.Round((double)src.Length * dstRate / srcRate));
        var dst = new short[dstLen];
        double ratio = (double)(src.Length - 1) / Math.Max(1, dstLen - 1);
        for (int i = 0; i < dstLen; i++)
        {
            double pos = i * ratio;
            int idx = Math.Clamp((int)pos, 0, src.Length - 1);
            int next = Math.Min(idx + 1, src.Length - 1);
            double frac = pos - idx;
            double v = src[idx] + (src[next] - src[idx]) * frac;
            dst[i] = (short)Math.Clamp((int)Math.Round(v), short.MinValue, short.MaxValue);
        }
        return dst;
    }

    public static async Task<ChapterExportResult> ExportChapterAsync(
        LibraryService library,
        AudioPlayer audioPlayer,
        string bookId,
        uint section,
        string bookTitle,
        string chapterTitle,
        string? bookLanguage,
        string outputDir,
        ChapterExportContent content = ChapterExportContent.AudioAndLrc,
        IProgress<(int Done, int Total)>? progress = null,
        CancellationToken ct = default,
        string? overrideVoiceId = null)
    {
        bool writeAudio = content != ChapterExportContent.LrcOnly;
        bool writeLrc = content != ChapterExportContent.AudioOnly;

        var rawSentences = await Task.Run(() => library.GetSpokenSentences(bookId, section), ct);
        var spoken = rawSentences
            .Select(s => (s ?? "").Trim())
            .Where(s => CardVoiceEngine.PlainSpokenText(s).Any(char.IsLetterOrDigit))
            .ToList();
        if (spoken.Count == 0)
            throw new UserFacingException("当前章节没有可朗读的正文内容");

        string lang = string.IsNullOrWhiteSpace(bookLanguage) ? "zh-CN" : bookLanguage.Trim();
        string? explicitOverride = string.IsNullOrWhiteSpace(overrideVoiceId) ? null : overrideVoiceId.Trim();
        string? cloudId = null;
        if (explicitOverride is not null)
        {
            if (CloudVoiceService.TryParseFullId(explicitOverride, out _, out _))
                cloudId = explicitOverride;
        }
        else
        {
            cloudId = audioPlayer.ActiveCloudVoiceId;
            if (string.IsNullOrWhiteSpace(cloudId))
            {
                string prefVoice = CastScriptWorker.NormalizeVoiceId(library.Prefs.GetVoiceForLanguage(lang))
                    ?? (library.Prefs.GetVoiceForLanguage(lang) ?? "");
                if (CloudVoiceService.TryParseFullId(prefVoice, out _, out _))
                    cloudId = prefVoice;
            }
        }

        using var mp3Stream = new MemoryStream();
        var pcmSamples = new List<short>(writeAudio ? spoken.Count * 12_000 : 0);
        uint targetWavRate = 0;
        bool? mp3Mode = null;

        var lrcLines = new List<LrcLine>(spoken.Count);
        ulong cursorMs = 0;

        progress?.Report((0, spoken.Count));

        for (int i = 0; i < spoken.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            string sentence = spoken[i];
            ulong durMs = 0;

            if (!string.IsNullOrEmpty(cloudId) && mp3Mode != false)
            {
                var raw = await library.CloudVoices.SynthesizeRawForExportAsync(cloudId, sentence, lang, ct);
                if (raw is { IsMp3: true } mp3Chunk && mp3Chunk.Bytes.Length > 0)
                {
                    var info = YuyueCoreMethods.StripMp3MetadataAndDuration(mp3Chunk.Bytes);
                    if (info.Frames.Length > 0)
                    {
                        if (writeAudio)
                        {
                            mp3Mode = true;
                            mp3Stream.Write(info.Frames, 0, info.Frames.Length);
                        }
                        durMs = info.DurationMs;
                    }
                }
                else if (raw is { Bytes.Length: > 44 } wavChunk)
                {
                    if (mp3Mode == true && writeAudio)
                    {
                        // Mixed fallback chunk in an MP3 stream: skip corrupt frame mixing cleanly
                        progress?.Report((i + 1, spoken.Count));
                        continue;
                    }
                    if (writeAudio) mp3Mode = false;
                    var (samples, rate) = AudioPlayer.DecodeWavPcm16Mono(wavChunk.Bytes);
                    if (samples.Length > 0)
                    {
                        uint effRate = rate > 0 ? rate : 24_000u;
                        if (writeAudio)
                        {
                            if (targetWavRate == 0) targetWavRate = effRate;
                            short[] aligned = effRate == targetWavRate ? samples : ResampleLinear(samples, effRate, targetWavRate);
                            pcmSamples.AddRange(aligned);
                            durMs = (ulong)Math.Round(aligned.Length * 1000.0 / targetWavRate);
                        }
                        else
                        {
                            durMs = (ulong)Math.Round(samples.Length * 1000.0 / effRate);
                        }
                    }
                }
            }
            else
            {
                byte[]? wav = await audioPlayer.SynthesizeVoiceWavAsync(sentence, explicitOverride, ct);
                if (wav is { Length: > 44 })
                {
                    if (writeAudio) mp3Mode = false;
                    var (samples, rate) = AudioPlayer.DecodeWavPcm16Mono(wav);
                    if (samples.Length > 0)
                    {
                        uint effRate = rate > 0 ? rate : 24_000u;
                        if (writeAudio)
                        {
                            if (targetWavRate == 0) targetWavRate = effRate;
                            short[] aligned = effRate == targetWavRate ? samples : ResampleLinear(samples, effRate, targetWavRate);
                            pcmSamples.AddRange(aligned);
                            durMs = (ulong)Math.Round(aligned.Length * 1000.0 / targetWavRate);
                        }
                        else
                        {
                            durMs = (ulong)Math.Round(samples.Length * 1000.0 / effRate);
                        }
                    }
                }
            }

            if (durMs > 0)
            {
                lrcLines.Add(new LrcLine(
                    StartMs: cursorMs,
                    EndMs: cursorMs + durMs,
                    Text: sentence,
                    Translation: null,
                    Words: Array.Empty<LrcWord>()));
                cursorMs += durMs;
            }
            progress?.Report((i + 1, spoken.Count));
        }

        if (lrcLines.Count == 0 || (writeAudio && (mp3Mode == true ? mp3Stream.Length == 0 : pcmSamples.Count == 0)))
            throw new UserFacingException("未能生成有效音频，请检查朗读声音配置后重试");

        Directory.CreateDirectory(outputDir);
        string safeBook = SanitizeFileName(bookTitle, "book");
        string safeChap = SanitizeFileName(chapterTitle, $"chapter-{section + 1}");
        string baseName = $"{safeBook} - {safeChap}";

        string? audioPath = null;
        if (writeAudio)
        {
            string audioExt = mp3Mode == true ? ".mp3" : ".wav";
            audioPath = Path.Combine(outputDir, baseName + audioExt);
            byte[] audioBytes = mp3Mode == true
                ? mp3Stream.ToArray()
                : EncodePcm16MonoWav(pcmSamples, targetWavRate);
            await File.WriteAllBytesAsync(audioPath, audioBytes, ct);
        }

        string? lrcPath = null;
        if (writeLrc)
        {
            lrcPath = Path.Combine(outputDir, baseName + ".lrc");
            var meta = new LrcMeta(
                Title: string.IsNullOrWhiteSpace(chapterTitle) ? bookTitle : chapterTitle,
                Artist: null,
                Album: string.IsNullOrWhiteSpace(bookTitle) ? null : bookTitle);
            string lrcText = YuyueCoreMethods.FormatLrc(lrcLines.ToArray(), meta, enhanced: false);
            await File.WriteAllTextAsync(lrcPath, lrcText, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false), ct);
        }

        return new ChapterExportResult(audioPath, lrcPath, content, lrcLines.Count, cursorMs);
    }

    private static string FormatProgressText(ChapterExportContent content, int done, int total) => content switch
    {
        ChapterExportContent.AudioOnly => L10n.Tr(
            $"正在生成音频（{done} / {total}）",
            $"Generating audio ({done} / {total})"),
        ChapterExportContent.LrcOnly => L10n.Tr(
            $"正在生成 LRC 字幕（{done} / {total}）",
            $"Generating LRC subtitles ({done} / {total})"),
        _ => L10n.Tr(
            $"正在生成音频与字幕（{done} / {total}）",
            $"Generating audio & subtitles ({done} / {total})"),
    };

    private static string SuccessToastText(ChapterExportContent content) => content switch
    {
        ChapterExportContent.AudioOnly => L10n.T("已导出音频"),
        ChapterExportContent.LrcOnly => L10n.T("已导出 LRC 字幕"),
        _ => L10n.T("已导出音频与 LRC 字幕"),
    };

    public static async Task ShowExportChapterDialogAsync(
        XamlRoot xamlRoot,
        Window ownerWindow,
        LibraryService library,
        AudioPlayer audioPlayer,
        string bookId,
        uint section,
        string bookTitle,
        string chapterTitle,
        string? bookLanguage,
        Action<string> showToast)
    {
        bool dark = ThemeHelper.IsDark(library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var uiQueue = ownerWindow.DispatcherQueue;

        using var cts = new CancellationTokenSource();
        ContentDialog? dlgRef = null;
        Task<ChapterExportResult>? exportTask = null;
        bool exportFinished = false;
        ChapterExportContent selectedContent = ChapterExportContent.AudioAndLrc;

        string checkLang = string.IsNullOrWhiteSpace(bookLanguage) ? "zh-CN" : bookLanguage.Trim();
        string defaultVoiceId = audioPlayer.ActiveCloudVoiceId
            ?? (CastScriptWorker.NormalizeVoiceId(library.Prefs.GetVoiceForLanguage(checkLang))
                ?? (library.Prefs.GetVoiceForLanguage(checkLang) ?? ""));
        string defaultVoiceLabel = string.IsNullOrWhiteSpace(audioPlayer.VoiceName) ? L10n.T("默认") : audioPlayer.VoiceName;
        bool defaultIsCloud = CloudVoiceService.TryParseFullId(defaultVoiceId, out _, out _);

        string? overrideVoiceId = null;
        string activeVoiceLabel = defaultVoiceLabel;
        bool activeIsCloud = defaultIsCloud;
        bool voicePickerOpen = false;
        string? selectedSourceFilter = null;
        string searchQuery = "";

        string VoiceSourceLabel(SpeechVoiceOption opt)
        {
            if (opt.Kind == SpeechVoiceKind.Cloud && CloudVoiceService.TryParseFullId(opt.Id, out var prov, out _))
                return CloudVoiceService.ProviderDisplayName(prov, library.Prefs);
            if (opt.Kind == SpeechVoiceKind.System)
                return L10n.T("系统自带");
            return L10n.T("本机离线");
        }

        string langPrefix = checkLang.Split('-', '_')[0].ToLowerInvariant();
        var allVoiceOpts = AudioPlayer.GetAllVoiceOptions(library, bookId)
            .Where(o =>
            {
                if (string.IsNullOrWhiteSpace(o.Language) || string.IsNullOrWhiteSpace(langPrefix)) return true;
                string optLangPrefix = o.Language.Split('-', '_')[0].ToLowerInvariant();
                return optLangPrefix == langPrefix || optLangPrefix == "multi" || optLangPrefix == "multilingual";
            })
            .ToList();

        string safeBook = SanitizeFileName(bookTitle, "book");
        string safeChap = SanitizeFileName(chapterTitle, $"chapter-{section + 1}");
        string previewBase = $"{safeBook} - {safeChap}";

        string CurrentAudioBadge() => activeIsCloud ? "MP3" : "WAV";
        string CurrentAudioExt() => activeIsCloud ? ".mp3" : ".wav";

        string FormatPreviewNames(ChapterExportContent c) => c switch
        {
            ChapterExportContent.AudioOnly => previewBase + CurrentAudioExt(),
            ChapterExportContent.LrcOnly => previewBase + ".lrc",
            _ => $"{previewBase}{CurrentAudioExt()} · {previewBase}.lrc",
        };

        Color okBorderColor = Color.FromArgb(115, p.Ok.R, p.Ok.G, p.Ok.B);
        Color okSoftBg = Color.FromArgb(30, p.Ok.R, p.Ok.G, p.Ok.B);
        Color ringIdleColor = Color.FromArgb(115, p.T3.R, p.T3.G, p.T3.B);

        var previewFilesTb = new TextBlock
        {
            Text = FormatPreviewNames(selectedContent),
            FontSize = 11,
            FontFamily = new FontFamily("Consolas"),
            Foreground = ThemeHelper.Brush(p.T2),
            TextTrimming = TextTrimming.CharacterEllipsis,
            HorizontalAlignment = HorizontalAlignment.Right,
        };

        var optionSpecs = new (ChapterExportContent Kind, string Title, string Summary, bool HasAudio, bool HasLrc)[]
        {
            (ChapterExportContent.AudioAndLrc, L10n.T("音频与字幕"), L10n.T("同时导出朗读音频与同步字幕"), true, true),
            (ChapterExportContent.AudioOnly, L10n.T("仅音频"), L10n.T("仅导出本章完整朗读音频"), true, false),
            (ChapterExportContent.LrcOnly, L10n.T("仅字幕"), L10n.T("仅导出带时间轴的同步字幕"), false, true),
        };

        var optionCards = new List<(ChapterExportContent Kind, Border Card, Border Radio, UIElement CheckIcon, TextBlock? AudioBadgeTb, List<TextBlock> BadgeTexts)>();

        void RefreshOptionCards()
        {
            string ab = CurrentAudioBadge();
            foreach (var item in optionCards)
            {
                bool on = item.Kind == selectedContent;
                item.Card.BorderBrush = ThemeHelper.Brush(on ? okBorderColor : p.Line);
                item.Card.BorderThickness = new Thickness(on ? 1.0 : 0.5);
                item.Radio.Background = on ? ThemeHelper.Brush(p.Ok) : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
                item.Radio.BorderBrush = ThemeHelper.Brush(on ? p.Ok : ringIdleColor);
                item.CheckIcon.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
                if (item.AudioBadgeTb is not null) item.AudioBadgeTb.Text = ab;
                foreach (var bt in item.BadgeTexts)
                    bt.Foreground = ThemeHelper.Brush(on ? p.T1 : p.T2);
            }
            previewFilesTb.Text = FormatPreviewNames(selectedContent);
        }

        var optionsStack = new StackPanel { Spacing = 8 };
        foreach (var spec in optionSpecs)
        {
            var checkGlyph = YYIcons.Make("checkmark", 10, new SolidColorBrush(Microsoft.UI.Colors.White));
            checkGlyph.HorizontalAlignment = HorizontalAlignment.Center;
            checkGlyph.VerticalAlignment = VerticalAlignment.Center;
            var radioCircle = new Border
            {
                Width = 17,
                Height = 17,
                CornerRadius = new CornerRadius(9),
                BorderThickness = new Thickness(1.25),
                Child = checkGlyph,
                VerticalAlignment = VerticalAlignment.Center,
            };

            var textCol = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            textCol.Children.Add(new TextBlock
            {
                Text = spec.Title,
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
            });
            textCol.Children.Add(new TextBlock
            {
                Text = spec.Summary,
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T2),
                TextTrimming = TextTrimming.CharacterEllipsis,
            });

            var badgesPanel = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var badgeTexts = new List<TextBlock>();
            TextBlock? audioBadgeTb = null;
            if (spec.HasAudio)
            {
                audioBadgeTb = new TextBlock
                {
                    Text = CurrentAudioBadge(),
                    FontSize = 10,
                    FontFamily = new FontFamily("Consolas"),
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T2),
                };
                badgeTexts.Add(audioBadgeTb);
                badgesPanel.Children.Add(new Border
                {
                    Background = ThemeHelper.Brush(p.Inset),
                    CornerRadius = new CornerRadius(5),
                    Padding = new Thickness(6, 2, 6, 2),
                    Child = audioBadgeTb,
                });
            }
            if (spec.HasLrc)
            {
                var lrcTb = new TextBlock
                {
                    Text = "LRC",
                    FontSize = 10,
                    FontFamily = new FontFamily("Consolas"),
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T2),
                };
                badgeTexts.Add(lrcTb);
                badgesPanel.Children.Add(new Border
                {
                    Background = ThemeHelper.Brush(p.Inset),
                    CornerRadius = new CornerRadius(5),
                    Padding = new Thickness(6, 2, 6, 2),
                    Child = lrcTb,
                });
            }

            var rowGrid = new Grid { ColumnSpacing = 10 };
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(radioCircle, 0);
            Grid.SetColumn(textCol, 1);
            Grid.SetColumn(badgesPanel, 2);
            rowGrid.Children.Add(radioCircle);
            rowGrid.Children.Add(textCol);
            rowGrid.Children.Add(badgesPanel);

            var cardBorder = new Border
            {
                Background = ThemeHelper.Brush(p.Card),
                CornerRadius = new CornerRadius(11),
                Padding = new Thickness(12, 10, 12, 10),
                Child = rowGrid,
            };

            var capturedKind = spec.Kind;
            var cardBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(0),
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = cardBorder,
            };
            cardBtn.Click += (_, _) =>
            {
                selectedContent = capturedKind;
                RefreshOptionCards();
            };

            optionCards.Add((spec.Kind, cardBorder, radioCircle, checkGlyph, audioBadgeTb, badgeTexts));
            optionsStack.Children.Add(cardBtn);
        }
        RefreshOptionCards();

        // Clickable voice row + airy inline temporary voice picker
        var voiceIconBadge = new Border
        {
            Width = 22,
            Height = 22,
            CornerRadius = new CornerRadius(11),
            Background = ThemeHelper.Brush(p.Inset),
            Child = YYIcons.Make("waveform", 11.5, ThemeHelper.Brush(p.T2)),
        };
        var voiceLabelTb = new TextBlock
        {
            Text = L10n.T("朗读声音"),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var onceBadge = new Border
        {
            Background = ThemeHelper.Brush(okSoftBg),
            CornerRadius = new CornerRadius(5),
            Padding = new Thickness(6, 2, 6, 2),
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
            Child = new TextBlock
            {
                Text = L10n.T("仅本次"),
                FontSize = 10,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.Ok),
            },
        };
        var voiceNameTb = new TextBlock
        {
            Text = activeVoiceLabel,
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var chevronHost = new ContentControl
        {
            VerticalAlignment = VerticalAlignment.Center,
            Content = YYIcons.Make("chevron-right", 12, ThemeHelper.Brush(p.T3)),
        };
        var voiceLeftStack = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { voiceIconBadge, voiceLabelTb, onceBadge },
        };
        var voiceRowGrid = new Grid { ColumnSpacing = 8 };
        voiceRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        voiceRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        voiceRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(voiceLeftStack, 0);
        Grid.SetColumn(voiceNameTb, 1);
        Grid.SetColumn(chevronHost, 2);
        voiceRowGrid.Children.Add(voiceLeftStack);
        voiceRowGrid.Children.Add(voiceNameTb);
        voiceRowGrid.Children.Add(chevronHost);

        var voiceCardBorder = new Border
        {
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            CornerRadius = new CornerRadius(11),
            Padding = new Thickness(12, 9, 12, 9),
            Child = voiceRowGrid,
        };
        var voiceCardBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = voiceCardBorder,
        };

        var restoreHintRow = new Grid { ColumnSpacing = 8, Margin = new Thickness(4, 0, 4, 0), Visibility = Visibility.Collapsed };
        restoreHintRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        restoreHintRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var restoreHintTb = new TextBlock
        {
            Text = L10n.T("仅本次导出生效，不影响当前朗读"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var restoreVoiceBtn = new Button
        {
            Content = new TextBlock
            {
                Text = L10n.T("恢复默认"),
                FontSize = 11,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.Ok),
            },
            Padding = new Thickness(4, 0, 4, 0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
        };
        Grid.SetColumn(restoreHintTb, 0);
        Grid.SetColumn(restoreVoiceBtn, 1);
        restoreHintRow.Children.Add(restoreHintTb);
        restoreHintRow.Children.Add(restoreVoiceBtn);

        var filterChipsPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        var voiceListPanel = new StackPanel { Spacing = 3 };
        var voiceListScroll = new ScrollViewer
        {
            Height = 224,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = voiceListPanel,
        };
        var voiceSearchBox = new TextBox
        {
            PlaceholderText = L10n.T("搜索声音名称或来源"),
            FontSize = 11.5,
            Visibility = allVoiceOpts.Count > 6 ? Visibility.Visible : Visibility.Collapsed,
        };

        var pickerInner = new StackPanel { Spacing = 8 };
        pickerInner.Children.Add(voiceSearchBox);
        pickerInner.Children.Add(new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = filterChipsPanel,
        });
        pickerInner.Children.Add(voiceListScroll);

        var voicePickerCard = new Border
        {
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            CornerRadius = new CornerRadius(11),
            Padding = new Thickness(10),
            Child = pickerInner,
        };

        var pickerFooterGrid = new Grid { ColumnSpacing = 8, Margin = new Thickness(2, 0, 2, 0) };
        pickerFooterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        pickerFooterGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var pickerFooterNoteTb = new TextBlock
        {
            Text = L10n.T("仅本次导出生效，不影响当前朗读"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var pickerRestoreBtn = new Button
        {
            Content = new TextBlock
            {
                Text = L10n.T("恢复默认"),
                FontSize = 11,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.Ok),
            },
            Padding = new Thickness(4, 0, 4, 0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Visibility = Visibility.Collapsed,
        };
        Grid.SetColumn(pickerFooterNoteTb, 0);
        Grid.SetColumn(pickerRestoreBtn, 1);
        pickerFooterGrid.Children.Add(pickerFooterNoteTb);
        pickerFooterGrid.Children.Add(pickerRestoreBtn);

        var mainHeader = YYChrome.MakeDialogHeader("导出本章音频与字幕", chapterTitle, () =>
        {
            try { cts.Cancel(); } catch { }
            dlgRef?.Hide();
        }, dark, titleSize: 15);

        var pickerBackBtn = new Button
        {
            Width = 28,
            Height = 28,
            MinWidth = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(14),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("chevron-left", 14, ThemeHelper.Brush(p.T2)),
        };
        ToolTipService.SetToolTip(pickerBackBtn, L10n.T("返回"));
        var pickerHeader = YYChrome.MakeDialogHeader("选择本次导出声音", L10n.T("仅本次"), () =>
        {
            try { cts.Cancel(); } catch { }
            dlgRef?.Hide();
        }, dark, leading: pickerBackBtn, titleSize: 15);
        pickerHeader.Visibility = Visibility.Collapsed;

        var setupPanel = new StackPanel { Spacing = 12 };
        var voicePickerPanel = new StackPanel { Spacing = 10, Visibility = Visibility.Collapsed };
        voicePickerPanel.Children.Add(voicePickerCard);
        voicePickerPanel.Children.Add(pickerFooterGrid);
        var progressPanel = new StackPanel { Spacing = 12, Visibility = Visibility.Collapsed };

        void RefreshVoiceUi()
        {
            bool overridden = !string.IsNullOrEmpty(overrideVoiceId) && !string.Equals(overrideVoiceId, defaultVoiceId, StringComparison.OrdinalIgnoreCase);
            voiceNameTb.Text = activeVoiceLabel;
            onceBadge.Visibility = overridden ? Visibility.Visible : Visibility.Collapsed;
            restoreHintRow.Visibility = overridden ? Visibility.Visible : Visibility.Collapsed;
            pickerRestoreBtn.Visibility = overridden ? Visibility.Visible : Visibility.Collapsed;
            bool showingProgress = progressPanel.Visibility == Visibility.Visible;
            bool showPicker = voicePickerOpen && !showingProgress;
            mainHeader.Visibility = showPicker ? Visibility.Collapsed : Visibility.Visible;
            pickerHeader.Visibility = showPicker ? Visibility.Visible : Visibility.Collapsed;
            setupPanel.Visibility = (!showPicker && !showingProgress) ? Visibility.Visible : Visibility.Collapsed;
            voicePickerPanel.Visibility = showPicker ? Visibility.Visible : Visibility.Collapsed;
            RefreshOptionCards();
        }

        void RebuildVoicePickerList()
        {
            filterChipsPanel.Children.Clear();
            var distinctSources = allVoiceOpts.Select(VoiceSourceLabel).Distinct().ToList();
            if (distinctSources.Count > 1)
            {
                void AddChip(string text, string? key)
                {
                    bool active = selectedSourceFilter == key;
                    var chip = new Button
                    {
                        Padding = new Thickness(8, 3, 8, 3),
                        CornerRadius = new CornerRadius(7),
                        BorderThickness = new Thickness(0),
                        Background = ThemeHelper.Brush(active ? okSoftBg : p.Inset),
                        UseSystemFocusVisuals = false,
                        Content = new TextBlock
                        {
                            Text = text,
                            FontSize = 10.5,
                            FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                            Foreground = ThemeHelper.Brush(active ? p.Ok : p.T2),
                        },
                    };
                    chip.Click += (_, _) =>
                    {
                        selectedSourceFilter = (selectedSourceFilter == key && key is not null) ? null : key;
                        RebuildVoicePickerList();
                    };
                    filterChipsPanel.Children.Add(chip);
                }
                AddChip(L10n.T("全部"), null);
                foreach (var src in distinctSources) AddChip(src, src);
            }

            voiceListPanel.Children.Clear();
            string q = (searchQuery ?? "").Trim();
            string activeId = overrideVoiceId ?? defaultVoiceId;
            var filtered = allVoiceOpts.Where(opt =>
            {
                string src = VoiceSourceLabel(opt);
                if (selectedSourceFilter is not null && src != selectedSourceFilter) return false;
                if (string.IsNullOrEmpty(q)) return true;
                return opt.Label.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || src.Contains(q, StringComparison.OrdinalIgnoreCase);
            }).ToList();

            if (filtered.Count == 0)
            {
                voiceListPanel.Children.Add(new TextBlock
                {
                    Text = L10n.T("未找到匹配的声音"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 12, 0, 12),
                });
                return;
            }

            foreach (var opt in filtered)
            {
                bool selected = string.Equals(opt.Id, activeId, StringComparison.OrdinalIgnoreCase);
                bool isCloudOpt = opt.Kind == SpeechVoiceKind.Cloud;
                string srcLabel = VoiceSourceLabel(opt);

                var nameTb = new TextBlock
                {
                    Text = opt.Label,
                    FontSize = 11.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                };
                var srcTb = new TextBlock
                {
                    Text = srcLabel,
                    FontSize = 10,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                };
                var leftCol = new StackPanel { Spacing = 1, Children = { nameTb, srcTb } };

                var fmtBadge = new Border
                {
                    Background = ThemeHelper.Brush(p.Inset),
                    CornerRadius = new CornerRadius(4),
                    Padding = new Thickness(5, 2, 5, 2),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock
                    {
                        Text = isCloudOpt ? "MP3" : "WAV",
                        FontSize = 9.5,
                        FontFamily = new FontFamily("Consolas"),
                        Foreground = ThemeHelper.Brush(p.T2),
                    },
                };
                var checkDot = new Border
                {
                    Width = 16,
                    Height = 16,
                    CornerRadius = new CornerRadius(8),
                    VerticalAlignment = VerticalAlignment.Center,
                    Background = selected ? ThemeHelper.Brush(p.Ok) : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    Child = selected ? YYIcons.Make("checkmark", 9, new SolidColorBrush(Microsoft.UI.Colors.White)) : null,
                };
                var rightRow = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 6,
                    VerticalAlignment = VerticalAlignment.Center,
                    Children = { fmtBadge, checkDot },
                };

                var itemGrid = new Grid { ColumnSpacing = 8 };
                itemGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                itemGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                Grid.SetColumn(leftCol, 0);
                Grid.SetColumn(rightRow, 1);
                itemGrid.Children.Add(leftCol);
                itemGrid.Children.Add(rightRow);

                var capturedOpt = opt;
                var rowBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(8, 6, 8, 6),
                    CornerRadius = new CornerRadius(8),
                    BorderThickness = new Thickness(0),
                    Background = selected ? ThemeHelper.Brush(okSoftBg) : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    UseSystemFocusVisuals = false,
                    Content = itemGrid,
                };
                rowBtn.Click += (_, _) =>
                {
                    overrideVoiceId = string.Equals(capturedOpt.Id, defaultVoiceId, StringComparison.OrdinalIgnoreCase) ? null : capturedOpt.Id;
                    activeVoiceLabel = overrideVoiceId is null ? defaultVoiceLabel : capturedOpt.Label;
                    activeIsCloud = overrideVoiceId is null ? defaultIsCloud : (capturedOpt.Kind == SpeechVoiceKind.Cloud);
                    voicePickerOpen = false;
                    RefreshVoiceUi();
                };
                voiceListPanel.Children.Add(rowBtn);
            }
        }

        voiceCardBtn.Click += (_, _) =>
        {
            voicePickerOpen = true;
            RebuildVoicePickerList();
            RefreshVoiceUi();
        };
        pickerBackBtn.Click += (_, _) =>
        {
            voicePickerOpen = false;
            RefreshVoiceUi();
        };
        restoreVoiceBtn.Click += (_, _) =>
        {
            overrideVoiceId = null;
            activeVoiceLabel = defaultVoiceLabel;
            activeIsCloud = defaultIsCloud;
            RefreshVoiceUi();
        };
        pickerRestoreBtn.Click += (_, _) =>
        {
            overrideVoiceId = null;
            activeVoiceLabel = defaultVoiceLabel;
            activeIsCloud = defaultIsCloud;
            voicePickerOpen = false;
            RefreshVoiceUi();
        };
        voiceSearchBox.TextChanged += (_, _) =>
        {
            searchQuery = voiceSearchBox.Text ?? "";
            RebuildVoicePickerList();
        };

        var voiceSection = new StackPanel { Spacing = 6 };
        voiceSection.Children.Add(voiceCardBtn);
        voiceSection.Children.Add(restoreHintRow);

        var previewRowGrid = new Grid { ColumnSpacing = 8, Margin = new Thickness(2, 0, 2, 0) };
        previewRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        previewRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var previewLabelTb = new TextBlock
        {
            Text = L10n.T("将保存为"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
        };
        Grid.SetColumn(previewLabelTb, 0);
        Grid.SetColumn(previewFilesTb, 1);
        previewRowGrid.Children.Add(previewLabelTb);
        previewRowGrid.Children.Add(previewFilesTb);

        var statusTb = new TextBlock
        {
            Text = FormatProgressText(selectedContent, 0, 0),
            FontSize = 12.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
        };
        var bar = new ProgressBar
        {
            Minimum = 0,
            Maximum = 100,
            Value = 0,
            IsIndeterminate = true,
            Foreground = ThemeHelper.Brush(p.Ok),
            Background = ThemeHelper.Brush(p.Inset),
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };

        var setupCancelBtn = YYChrome.MakeDialogButton("取消", () =>
        {
            dlgRef?.Hide();
        }, dark, library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 16);

        Button? startExportBtn = null;
        async Task BeginPickAndExportAsync()
        {
            if (startExportBtn is not null) startExportBtn.IsEnabled = false;
            try
            {
                string? folder = await NativePickerHelper.PickSingleFolderAsync(ownerWindow);
                if (string.IsNullOrWhiteSpace(folder) || cts.IsCancellationRequested)
                {
                    if (startExportBtn is not null) startExportBtn.IsEnabled = true;
                    return;
                }

                ChapterExportContent chosen = selectedContent;
                voicePickerOpen = false;
                statusTb.Text = FormatProgressText(chosen, 0, 0);
                bar.IsIndeterminate = true;
                bar.Value = 0;
                mainHeader.Visibility = Visibility.Visible;
                pickerHeader.Visibility = Visibility.Collapsed;
                voicePickerPanel.Visibility = Visibility.Collapsed;
                setupPanel.Visibility = Visibility.Collapsed;
                progressPanel.Visibility = Visibility.Visible;

                var progress = new Progress<(int Done, int Total)>(st =>
                {
                    uiQueue?.TryEnqueue(() =>
                    {
                        statusTb.Text = FormatProgressText(chosen, st.Done, st.Total);
                        if (st.Total > 0)
                        {
                            bar.IsIndeterminate = false;
                            bar.Value = Math.Clamp(st.Done * 100.0 / st.Total, 0, 100);
                        }
                    });
                });

                exportTask = ExportChapterAsync(
                    library,
                    audioPlayer,
                    bookId,
                    section,
                    bookTitle,
                    chapterTitle,
                    bookLanguage,
                    folder,
                    chosen,
                    progress,
                    cts.Token,
                    overrideVoiceId);

                _ = exportTask.ContinueWith(t =>
                {
                    uiQueue?.TryEnqueue(() =>
                    {
                        exportFinished = true;
                        bool canceled = t.IsCanceled || cts.IsCancellationRequested;
                        try { dlgRef?.Hide(); } catch { }
                        if (canceled) return;
                        if (t.IsFaulted)
                        {
                            var ex = t.Exception?.GetBaseException() ?? t.Exception;
                            showToast(UserErrorFormatter.Format(ex ?? new Exception(), "导出失败，请稍后重试"));
                        }
                        else
                        {
                            showToast(SuccessToastText(chosen));
                        }
                    });
                }, TaskScheduler.Default);
            }
            catch (Exception ex)
            {
                if (startExportBtn is not null) startExportBtn.IsEnabled = true;
                showToast(UserErrorFormatter.Format(ex, "导出失败，请稍后重试"));
            }
        }

        startExportBtn = YYChrome.MakeDialogButton("选择文件夹并导出", () =>
        {
            _ = BeginPickAndExportAsync();
        }, dark, library.Prefs.Tint, "primary", height: 32, horizontalPadding: 16);

        setupPanel.Children.Add(voiceSection);
        setupPanel.Children.Add(optionsStack);
        setupPanel.Children.Add(previewRowGrid);
        setupPanel.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 4, 0, 0),
            Children = { setupCancelBtn, startExportBtn },
        });

        var progressCancelBtn = YYChrome.MakeDialogButton("取消", () =>
        {
            try { cts.Cancel(); } catch { }
            dlgRef?.Hide();
        }, dark, library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 18);

        progressPanel.Children.Add(statusTb);
        progressPanel.Children.Add(bar);
        progressPanel.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
            Children = { progressCancelBtn },
        });

        var body = new StackPanel { Spacing = 12, Padding = new Thickness(20, 16, 20, 16) };
        body.Children.Add(mainHeader);
        body.Children.Add(pickerHeader);
        body.Children.Add(setupPanel);
        body.Children.Add(voicePickerPanel);
        body.Children.Add(progressPanel);

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 440, body, tint: library.Prefs.Tint);
        dlgRef.Closed += (_, _) =>
        {
            if (!exportFinished)
                try { cts.Cancel(); } catch { }
        };

        await dlgRef.ShowSafeAsync(library.Prefs.Tint);
        if (exportTask is not null)
        {
            try { await exportTask; } catch { }
        }
    }
}
