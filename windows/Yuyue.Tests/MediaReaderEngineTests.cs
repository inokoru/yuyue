using System.Text;
using Xunit;
using Yuyue.Core;
using Yuyue.Reader;

namespace Yuyue.Tests;

public sealed class MediaReaderEngineTests
{
    [Fact]
    public void BuildAudiobookLines_GroupsIntoEditorialParagraphsByGapAndLength()
    {
        var raw = new List<AudiobookTranscriptLine>
        {
            new("a0", 0.0, 2.0, "窗外下着细雨。"),
            new("a1", 2.1, 4.2, "灯影落在纸面上。"),
            new("a2", 4.3, 6.0, "茶杯还留着温热。"),
            new("a3", 8.0, 10.5, "停顿超过一点三五秒后开始新段。"),
        };

        var lines = MediaReaderHTMLBuilder.BuildAudiobookLines(raw, forceParagraphEvery: 3);

        Assert.Equal(4, lines.Count);
        Assert.True(lines[0].ParagraphBreakBefore);
        Assert.False(lines[1].ParagraphBreakBefore);
        Assert.False(lines[2].ParagraphBreakBefore);
        Assert.True(lines[3].ParagraphBreakBefore);
        Assert.Equal(3, lines[3].Index);
    }

    [Fact]
    public void BuildBodyInnerHtml_AudiobookRendersSilkThreadAndSentenceSpans()
    {
        var doc = new MediaReaderDocument(
            DocKey: "ab-book1-ch0",
            Kind: MediaReaderKind.Audiobook,
            Section: 0,
            Lang: "zh-Hans",
            Kicker: "鲁迅",
            Title: "第一章 · 序言",
            Subtitle: "配对电子书 · 同步跟读",
            IsSoloPodcast: false,
            Lines:
            [
                new MediaReaderLine(0, "l0", 0.0, 3.0, "第一句<测试>&正文。", ParagraphBreakBefore: true),
                new MediaReaderLine(1, "l1", 3.1, 6.0, "第二句继续。", ParagraphBreakBefore: false),
            ],
            ChapterNumber: "第 1 章");

        string html = MediaReaderHTMLBuilder.BuildBodyInnerHtml(doc);

        Assert.Contains("yy-ab-head", html);
        Assert.Contains("yy-ab-num", html);
        Assert.Contains("yy-ab-prose", html);
        Assert.Contains("yy-ab-breath", html);
        Assert.Contains("<span class=\"s\" data-s=\"0\">第一句&lt;测试&gt;&amp;正文。</span>", html);
        Assert.Contains("<span class=\"s\" data-s=\"1\">第二句继续。</span>", html);
    }

    [Fact]
    public void BuildBodyInnerHtml_MultiSpeakerPodcastRendersPillsAdsFillersBookRefsAndCoach()
    {
        var doc = new MediaReaderDocument(
            DocKey: "pod-ep1",
            Kind: MediaReaderKind.Podcast,
            Section: 0,
            Lang: "zh-Hans",
            Kicker: "书房电台 · 24 分",
            Title: "聊一聊深度阅读",
            Subtitle: "双语助教",
            IsSoloPodcast: false,
            Lines:
            [
                new MediaReaderLine(
                    Index: 0,
                    Id: "s0",
                    StartSec: 12.0,
                    EndSec: 18.0,
                    Text: "呃，我们今天从这本书聊起。",
                    Speaker: "林舟",
                    SpeakerSlot: 0,
                    ParagraphBreakBefore: true,
                    AdNoticeBefore: "已静默折叠赞助口播（00:30）",
                    MarkFillers: true,
                    TranslationText: "Let's start from this book today.",
                    CoachNote: "start from · 从…讲起",
                    BookRefTitle: "呐喊"),
                new MediaReaderLine(
                    Index: 1,
                    Id: "s1",
                    StartSec: 19.0,
                    EndSec: 25.0,
                    Text: "嗯，确实非常值得重读。",
                    Speaker: "苏青",
                    SpeakerSlot: 1,
                    ParagraphBreakBefore: false,
                    MarkFillers: true),
            ],
            ShowMonogram: "书房电台");

        string html = MediaReaderHTMLBuilder.BuildBodyInnerHtml(doc);

        Assert.Contains("yy-pod-emblem", html);
        Assert.Contains("yy-pod-ad-pill", html);
        Assert.Contains("data-speaker-slot=\"0\"", html);
        Assert.Contains("data-speaker-slot=\"1\"", html);
        Assert.Contains("<span class=\"yy-filler\">呃，</span>", html);
        Assert.Contains("yy-pod-bookref", html);
        Assert.Contains("《呐喊》", html);
        Assert.Contains("yy-pod-coach-card", html);
        Assert.Contains("yy-pod-coach-note", html);
    }

    [Fact]
    public void BuildBodyInnerHtml_SoloPodcastUsesSoloEditorialBlocks()
    {
        var doc = new MediaReaderDocument(
            DocKey: "pod-solo",
            Kind: MediaReaderKind.Podcast,
            Section: 0,
            Lang: "en",
            Kicker: "Daily Note · 8 min",
            Title: "Morning Thoughts",
            Subtitle: "Original",
            IsSoloPodcast: true,
            Lines:
            [
                new MediaReaderLine(0, "s0", 0.0, 4.0, "Hello world.", ParagraphBreakBefore: true, MarkFillers: true),
                new MediaReaderLine(1, "s1", 4.1, 8.0, "Second sentence.", ParagraphBreakBefore: false, MarkFillers: true),
            ],
            ShowMonogram: "Daily");

        string html = MediaReaderHTMLBuilder.BuildBodyInnerHtml(doc);

        Assert.Contains("yy-pod-solo", html);
        Assert.Contains("yy-pod-solo-dot", html);
        Assert.Contains("Hello world.</span> <span class=\"s\" data-s=\"1\">Second sentence.</span>", html);
    }

    [Fact]
    public void BuildFullDocument_IncludesRootFlagsAndReaderAssets()
    {
        var doc = new MediaReaderDocument(
            DocKey: "ab-doc",
            Kind: MediaReaderKind.Audiobook,
            Section: 2,
            Lang: "zh-Hans",
            Kicker: "",
            Title: "第三章",
            Subtitle: "",
            IsSoloPodcast: false,
            Lines: [new MediaReaderLine(0, "s0", 0.0, 2.0, "正文。", ParagraphBreakBefore: true)]);

        string html = MediaReaderHTMLBuilder.BuildFullDocument(
            doc,
            paperCssId: "kami",
            fontSize: 18.0,
            topInset: 24.0,
            bottomInset: 68.0,
            sideMargin: 44.0,
            readHighlight: ReadHighlightStyle.Sweep,
            hasCustomFont: true,
            einkOn: false,
            einkGrayscale: false,
            audioFocus: true,
            cleanFillers: true,
            blindBlur: true,
            fontFaceCss: "@font-face{font-family:\"yy-test\";src:url(\"/fonts/a.woff2\");}");

        Assert.Contains("data-yy-kind=\"audiobook\"", html);
        Assert.Contains("data-yy-mode=\"scrolled\"", html);
        Assert.Contains("data-yy-ink-style=\"sweep\"", html);
        Assert.Contains("data-yy-audio-focus=\"1\"", html);
        Assert.Contains("data-yy-clean-fillers=\"1\"", html);
        Assert.Contains("data-yy-blind=\"1\"", html);
        Assert.Contains("data-yy-font=\"1\"", html);
        Assert.Contains("/app/reader.css", html);
        Assert.Contains("/app/reader.js", html);
        Assert.Contains("data-section=\"2\"", html);
    }

    [Fact]
    public void FormatClock_Search_MarksRoundTrip_And_DuplicateClipDetectionWork()
    {
        Assert.Equal("01:05", MediaReaderHTMLBuilder.FormatClock(65.2));
        Assert.Equal("1:01:05", MediaReaderHTMLBuilder.FormatClock(3665.9));

        var lines = new List<MediaReaderLine>
        {
            new(0, "l0", 10.0, 15.0, "Read deep, read slow."),
            new(1, "l1", 16.0, 20.0, "No match here."),
        };
        var hits = MediaReaderHTMLBuilder.FindSearchHits(lines, "read");
        Assert.Equal(2, hits.Count);
        Assert.Equal(0, hits[0].Nth);
        Assert.Equal(1, hits[1].Nth);

        var marks = new List<MediaReaderMark>
        {
            new("m1", 0, new TextPoint(0, 0), new TextPoint(0, 9), "Read deep", MarkStyle.Blue, "好句", 10.0, 15.0, 1700000000000L),
        };
        string json = MediaReaderHTMLBuilder.SerializeMarksJson(marks);
        var restored = MediaReaderHTMLBuilder.DeserializeMarksJson(json);
        Assert.Single(restored);
        Assert.Equal("m1", restored[0].Id);
        Assert.Equal(MarkStyle.Blue, restored[0].Style);
        Assert.Equal("好句", restored[0].Note);

        string md = MediaReaderHTMLBuilder.FormatNotesMarkdown("标题", "副标题", restored);
        Assert.Contains("# 标题", md);
        Assert.Contains("[00:10] Read deep", md);
        Assert.Contains("好句", md);

        Assert.True(MediaReaderHTMLBuilder.IsDuplicatePodcastClip(10.0, 14.0, "Hello", 10.4, 14.5, "Hello"));
        Assert.False(MediaReaderHTMLBuilder.IsDuplicatePodcastClip(10.0, 14.0, "Hello", 35.0, 40.0, "World"));
        Assert.True(MediaReaderHTMLBuilder.ShouldDetachScroll(visibleSentence: 30, activeIndex: 10, currentDetached: false, out var dir));
        Assert.Equal(MediaDetachDirection.Above, dir);
        Assert.False(MediaReaderHTMLBuilder.ShouldDetachScroll(visibleSentence: 12, activeIndex: 10, currentDetached: true, out _));
        Assert.NotEmpty(Encoding.UTF8.GetBytes(md));
    }
}
