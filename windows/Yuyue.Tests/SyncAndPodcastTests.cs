using System;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using Xunit;
using Yuyue.Audiobook;
using Yuyue.Core;
using Yuyue.Podcast;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class SyncAndPodcastTests
{
    [Fact]
    public void BuildWebDavFolderUrl_EscapesNestedCjkAndSpaceSegments()
    {
        string url = SyncService.BuildWebDavFolderUrl("https://dav.jianguoyun.com/dav/", "语阅 书库/子目录/sync");
        Assert.StartsWith("https://dav.jianguoyun.com/dav/", url);
        Assert.EndsWith("/sync/", url);
        Assert.DoesNotContain(" ", url);
        Assert.Contains("%E8%AF%AD%E9%98%85%20%E4%B9%A6%E5%BA%93", url);
        Assert.Contains("%E5%AD%90%E7%9B%AE%E5%BD%95", url);
    }

    [Fact]
    public void BuildWebDavFolderUrl_HandlesEmptyOrRootFolder()
    {
        Assert.Equal("https://example.com/dav/", SyncService.BuildWebDavFolderUrl("https://example.com/dav", ""));
        Assert.Equal("https://example.com/dav/", SyncService.BuildWebDavFolderUrl("https://example.com/dav/", " / \\ "));
        Assert.Equal("http://192.168.1.5:5244/dav/baidu/yuyue/", SyncService.BuildWebDavFolderUrl("http://192.168.1.5:5244/dav/baidu", "yuyue"));
    }

    [Fact]
    public void SyncSchedulingPolicy_ThrottlesForegroundAndUsesConservativeKeepUpInterval()
    {
        Assert.Equal(System.TimeSpan.FromMinutes(2), SyncService.ForegroundMinInterval);
        Assert.Equal(System.TimeSpan.FromMinutes(30), SyncService.KeepUpInterval);
        Assert.Equal(System.TimeSpan.FromSeconds(3), SyncService.ExitFlushTimeout);

        var now = new DateTimeOffset(2026, 12, 8, 12, 0, 0, System.TimeSpan.Zero);
        Assert.True(SyncService.ShouldRunForegroundSync(now, null, hasPendingLocalChanges: false));
        Assert.False(SyncService.ShouldRunForegroundSync(now, now.AddSeconds(-60), hasPendingLocalChanges: false));
        Assert.True(SyncService.ShouldRunForegroundSync(now, now.AddSeconds(-60), hasPendingLocalChanges: true));
        Assert.True(SyncService.ShouldRunForegroundSync(now, now.AddMinutes(-2), hasPendingLocalChanges: false));
    }

    [Fact]
    public void WebDavPinnedTlsHelpers_NormalizeFingerprintsAndHostPortsAndStripHtml()
    {
        string raw = "AB:CD:" + string.Concat(Enumerable.Repeat("01", 30));
        string? norm = WebDavCheckService.NormalizeSha256(raw);
        Assert.NotNull(norm);
        Assert.Equal(64, norm!.Length);
        Assert.StartsWith("AB:CD:01:01", WebDavCheckService.FormatFingerprint(norm));
        Assert.Null(WebDavCheckService.NormalizeSha256("not-a-sha256"));

        Assert.Equal("nas.local:443", WebDavCheckService.CanonicalHostPort(new Uri("https://NAS.Local/dav/")));
        Assert.Equal("192.168.1.5:5006", WebDavCheckService.CanonicalHostPort(new Uri("https://192.168.1.5:5006/dav/")));
        Assert.Null(WebDavCheckService.ExtractServerDetail("<html><body>405</body></html>", "text/html"));
        Assert.Equal("Method Not Allowed", WebDavCheckService.ExtractServerDetail("  Method\n Not Allowed ", "text/plain"));
    }

    [Fact]
    public void S3CoreSigningAndParsing_HandlesProvidersAndPagination()
    {
        var r2 = new S3Config(
            "https://acct.r2.cloudflarestorage.com/",
            "yuyue-books",
            "AKIAIOSFODNN7EXAMPLE",
            "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            "",
            "语阅",
            S3Addressing.Auto,
            "");
        var resolved = YuyueCoreMethods.S3ResolveEndpoint(r2);
        Assert.Equal("auto", resolved.Region);
        Assert.False(resolved.VirtualHosted);
        Assert.Equal("语阅", resolved.Prefix);
        Assert.Equal("Yuyue/1.0", resolved.UserAgent);

        var listReq = YuyueCoreMethods.S3SignList(r2, null, 100u, 1_700_000_000L);
        Assert.Equal("GET", listReq.Method);
        Assert.Contains("list-type=2", listReq.Url);
        Assert.Contains("prefix=%E8%AF%AD%E9%98%85%2F", listReq.Url);
        using var httpReq = SyncService.S3SyncFolder.BuildRequest(listReq);
        Assert.True(httpReq.Headers.Contains("Authorization"));
        Assert.True(httpReq.Headers.Contains("x-amz-date"));
        Assert.True(httpReq.Headers.Contains("x-amz-content-sha256"));
        Assert.Equal("Yuyue/1.0", httpReq.Headers.GetValues("User-Agent").Single());

        var customUa = new S3Config(
            "https://acct.r2.cloudflarestorage.com/",
            "yuyue-books",
            "AKIAIOSFODNN7EXAMPLE",
            "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            "",
            "语阅",
            S3Addressing.Auto,
            "  MyClient/1.0  ");
        Assert.Equal("MyClient/1.0", YuyueCoreMethods.S3ResolveEndpoint(customUa).UserAgent);
        var customListReq = YuyueCoreMethods.S3SignList(customUa, null, 100u, 1_700_000_000L);
        using var customHttpReq = SyncService.S3SyncFolder.BuildRequest(customListReq);
        Assert.Equal("MyClient/1.0", customHttpReq.Headers.GetValues("User-Agent").Single());
        Assert.Equal(
            httpReq.Headers.GetValues("Authorization").Single(),
            customHttpReq.Headers.GetValues("Authorization").Single());

        string xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
              <IsTruncated>true</IsTruncated>
              <NextContinuationToken>next-tok</NextContinuationToken>
              <Contents>
                <Key>语阅/devA.yuyue-sync.json</Key>
                <LastModified>2026-12-01T00:00:00.000Z</LastModified>
                <ETag>"etagA"</ETag>
                <Size>42</Size>
              </Contents>
            </ListBucketResult>
            """;
        var page = YuyueCoreMethods.S3ParseList(xml, "语阅");
        Assert.Equal("next-tok", page.NextContinuationToken);
        Assert.Single(page.Items);
        Assert.Equal("devA.yuyue-sync.json", page.Items[0].Name);
        Assert.Equal("etagA|2026-12-01T00:00:00.000Z|42", page.Items[0].Tag);

        Assert.Equal(S3Addressing.Path, SyncService.ParseS3Addressing("path"));
        Assert.Equal(S3Addressing.VirtualHosted, SyncService.ParseS3Addressing("virtual"));
        Assert.Equal(S3Addressing.Auto, SyncService.ParseS3Addressing("auto"));

        var defaultPrefs = new DevicePrefs();
        Assert.Equal("yuyue", defaultPrefs.WebDavFolder);
        Assert.Equal("yuyue", defaultPrefs.S3Prefix);
        Assert.Equal("", defaultPrefs.S3UserAgent);
        Assert.False(defaultPrefs.KosyncEnabled);
        Assert.Equal("binary", defaultPrefs.KosyncMatchMode);
    }

    [Fact]
    public void KosyncCoreRequestsAndOpdsInference_MatchSpecAndRoundtrip()
    {
        Assert.Equal(
            "https://orbit.example.com/api/v1/koreader",
            YuyueCoreMethods.KosyncInferServerFromOpds("https://orbit.example.com/api/v1/opds"));
        Assert.Equal(
            "http://192.168.1.8:25600/koreader",
            YuyueCoreMethods.KosyncInferServerFromOpds("http://192.168.1.8:25600/opds/v1.2/catalog"));
        Assert.Equal(
            "https://orbit.example.com/api/v1/koreader",
            YuyueCoreMethods.KosyncNormalizeServerUrl("https://orbit.example.com/api/v1/koreader/syncs/progress/"));

        var cfg = new KosyncConfig(
            "https://orbit.example.com/api/v1/koreader",
            "alice",
            "secret",
            "Windows PC",
            KosyncMatchMode.Binary);
        var authSpec = YuyueCoreMethods.KosyncBuildAuthRequest(cfg);
        using var authReq = KosyncService.BuildRequest(authSpec);
        Assert.Equal(HttpMethod.Get, authReq.Method);
        Assert.Equal("https://orbit.example.com/api/v1/koreader/users/auth", authReq.RequestUri!.ToString());
        Assert.Equal("application/vnd.koreader.v1+json", authReq.Headers.GetValues("Accept").Single());
        Assert.Equal("alice", authReq.Headers.GetValues("x-auth-user").Single());
        Assert.Equal("5ebe2294ecd0e0f08eab7690d2a6ee69", authReq.Headers.GetValues("x-auth-key").Single());

        Assert.Equal(KosyncErrorKind.Unauthorized, YuyueCoreMethods.KosyncClassifyHttpError(401, ""));
        Assert.Equal(KosyncErrorKind.PreconditionFailed, YuyueCoreMethods.KosyncClassifyHttpError(412, ""));
        Assert.Equal(KosyncErrorKind.RateLimited, YuyueCoreMethods.KosyncClassifyHttpError(429, ""));

        string tmpDir = Path.Combine(Path.GetTempPath(), $"yuyue-kosync-win-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmpDir);
        try
        {
            string txtPath = Path.Combine(tmpDir, "orbit.txt");
            File.WriteAllText(txtPath, string.Join("\n\n", Enumerable.Range(1, 30).Select(i => $"第{i}段测试内容，用于验证 Windows KOReader 进度同步。")));
            using var coreA = YuyueCore.Open(Path.Combine(tmpDir, "libA"), "Windows PC", "windows");
            using var coreB = YuyueCore.Open(Path.Combine(tmpDir, "libB"), "Kobo", "windows");
            var bookA = coreA.ImportBook(txtPath);
            var bookB = coreB.ImportBook(txtPath);
            coreA.SaveProgress(bookA.Id, new Position(0u, 18u));

            var payload = coreA.KosyncPreparePush(bookA.Id, KosyncMatchMode.Binary, "Windows PC", false);
            Assert.NotNull(payload);
            var putSpec = YuyueCoreMethods.KosyncBuildPutRequest(cfg, payload!);
            using var putReq = KosyncService.BuildRequest(putSpec);
            Assert.Equal(HttpMethod.Put, putReq.Method);
            Assert.NotNull(putReq.Content);
            Assert.Equal("application/json", putReq.Content!.Headers.ContentType?.MediaType);

            long futureSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 120;
            string remoteJson = $"{{\"document\":\"{payload!.Document}\",\"percentage\":{payload.Percentage.ToString(System.Globalization.CultureInfo.InvariantCulture)},\"progress\":\"{payload.Progress}\",\"device\":\"BookOrbit\",\"device_id\":\"bookorbit-web\",\"timestamp\":{futureSec}}}";
            var parsed = YuyueCoreMethods.KosyncParseProgressResponse(remoteJson);
            Assert.NotNull(parsed);
            var outcome = coreB.KosyncApplyPull(bookB.Id, parsed!);
            Assert.Equal(KosyncPullStatus.Applied, outcome.Status);
            var latestB = coreB.LatestProgress(bookB.Id);
            Assert.NotNull(latestB);
            Assert.False(latestB!.ThisDevice);
            Assert.Equal("BookOrbit", latestB.DeviceName);
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void MergeJsonObjectKeys_PreservesLocalAndAddsMissingRemoteEntries()
    {
        string local = """{"q1":{"answer":"local-a"},"q2":{"answer":"local-b"}}""";
        string remote = """{"q1":{"answer":"remote-a"},"q3":{"answer":"remote-c"}}""";

        string? merged = SyncService.MergeJsonObjectKeys(local, remote, out bool added);
        Assert.True(added);
        Assert.NotNull(merged);

        using var doc = JsonDocument.Parse(merged!);
        Assert.Equal("local-a", doc.RootElement.GetProperty("q1").GetProperty("answer").GetString());
        Assert.Equal("local-b", doc.RootElement.GetProperty("q2").GetProperty("answer").GetString());
        Assert.Equal("remote-c", doc.RootElement.GetProperty("q3").GetProperty("answer").GetString());
    }

    [Fact]
    public void MergeJsonObjectKeys_ReturnsFalseWhenNoNewKeys()
    {
        string local = """{"a":1,"b":2}""";
        string remote = """{"a":99}""";

        SyncService.MergeJsonObjectKeys(local, remote, out bool added);
        Assert.False(added);
    }

    [Fact]
    public void MdnsAnnouncementPacket_ContainsPtrSrvTxtAndARecords()
    {
        byte[] pkt = RecordingShareServer.BuildMdnsAnnouncementPacket("Yuyue-PC", 53842, IPAddress.Parse("192.168.1.42"));
        Assert.True(pkt.Length > 40);
        // Header flags = 0x8400 (QR=1, AA=1), ANCOUNT = 4
        Assert.Equal(0x84, pkt[2]);
        Assert.Equal(0x00, pkt[3]);
        Assert.Equal(0x00, pkt[6]);
        Assert.Equal(0x04, pkt[7]);
        // Announcement (QR=1) must NOT trigger query responder (prevents mDNS reply loops)
        Assert.False(RecordingShareServer.ContainsMdnsServiceQuery(pkt, "_yuyue-rec"));
        string ascii = Encoding.ASCII.GetString(pkt);
        Assert.Contains("_yuyue-rec", ascii);
        Assert.Contains("Yuyue-PC", ascii);
        // Contains IPv4 bytes 192.168.1.42
        byte[] ip = [192, 168, 1, 42];
        Assert.True(pkt.AsSpan().IndexOf(ip) >= 0);

        // Simulated client mDNS query (QR=0) MUST be detected
        byte[] query = new byte[12 + "_yuyue-rec._tcp.local".Length];
        Encoding.ASCII.GetBytes("_yuyue-rec._tcp.local", query.AsSpan(12));
        Assert.True(RecordingShareServer.ContainsMdnsServiceQuery(query, "_yuyue-rec"));
    }

    [Fact]
    public void GroupWordsIntoMagazineSentences_SplitsByPunctuationAndPause()
    {
        HeardWord[] words =
        [
            new("Hello", 0.0, 0.4),
            new("world.", 0.4, 0.9),
            new("Next", 1.1, 1.4),
            new("sentence", 1.4, 1.9),
            new("after", 4.0, 4.4),
            new("pause", 4.4, 4.8),
        ];

        var sents = PodcastService.GroupWordsIntoMagazineSentences(words, "Host", "en-US");
        Assert.Equal(3, sents.Length);
        Assert.Equal("Hello world.", sents[0].TextOrig);
        Assert.Equal("Next sentence", sents[1].TextOrig);
        Assert.Equal("after pause", sents[2].TextOrig);
        Assert.Equal(0.0, sents[0].T0);
        Assert.Equal(4.0, sents[2].T0);
        Assert.Equal(2, sents[0].Words.Length);
        Assert.Equal(0u, sents[0].Words[0].StartU16);
        Assert.Equal(5u, sents[0].Words[0].EndU16);
        Assert.Equal(0.4, sents[0].Words[1].T0);
    }

    [Fact]
    public void WindowsTranscriber_RejectsHtmlProbeAndHtmlApiResponseCleanly()
    {
        Assert.False(WindowsTranscriber.IsOpenAiModelsJson("<!DOCTYPE html><html><body>Index</body></html>"));
        Assert.False(WindowsTranscriber.IsOpenAiModelsJson(""));
        Assert.False(WindowsTranscriber.IsOpenAiModelsJson("{\"status\":\"ok\"}"));
        Assert.True(WindowsTranscriber.IsOpenAiModelsJson("{\"object\":\"list\",\"data\":[{\"id\":\"whisper-1\"}]}"));

        var ex = Assert.ThrowsAny<InvalidOperationException>(() =>
            WindowsTranscriber.ParseWhisperJsonResponse("<!DOCTYPE html><html></html>", 0.0, "127.0.0.1:8080", 200, "text/html"));
        Assert.Contains("127.0.0.1:8080", ex.Message);
        Assert.Contains("200", ex.Message);
        Assert.Contains("text/html", ex.Message);

        var parsed = WindowsTranscriber.ParseWhisperJsonResponse(
            "{\"words\":[{\"word\":\"你好\",\"start\":0.2,\"end\":0.7}]}",
            10.0,
            "127.0.0.1:8000",
            200,
            "application/json");
        Assert.Single(parsed);
        Assert.Equal("你好", parsed[0].Text);
        Assert.Equal(10.2, parsed[0].T0, 4);
    }

    [Fact]
    public void PodcastStepMode_GuidePrefIsIndependentAndSeekGuardProtectsSwitch()
    {
        var prefs = new DevicePrefs { StepGuideSeen = true };
        Assert.False(prefs.PodcastStepGuideSeen);

        var t0 = new DateTime(2026, 12, 7, 10, 0, 0, DateTimeKind.Utc);
        var until = t0.AddMilliseconds(2500);

        // Unopened stream always holds so initial 00:00 never resets UI or trips boundaries.
        Assert.True(PodcastWorkspaceBuilder.ShouldHoldExternalSeekGuard(
            mediaOpened: false, seekPending: false, guardTargetSec: 16.0, currentPosSec: 0.0, nowUtc: t0, guardUntilUtc: until));

        // Backward switch (e.g. 34s -> 16s): holds while SeekCompleted hasn't fired or position is still stale.
        Assert.True(PodcastWorkspaceBuilder.ShouldHoldExternalSeekGuard(
            mediaOpened: true, seekPending: true, guardTargetSec: 16.0, currentPosSec: 16.0, nowUtc: t0, guardUntilUtc: until));
        Assert.True(PodcastWorkspaceBuilder.ShouldHoldExternalSeekGuard(
            mediaOpened: true, seekPending: false, guardTargetSec: 16.0, currentPosSec: 34.0, nowUtc: t0.AddMilliseconds(600), guardUntilUtc: until));

        // Releases immediately once opened, SeekCompleted fired, and keyframe position landed near target.
        Assert.False(PodcastWorkspaceBuilder.ShouldHoldExternalSeekGuard(
            mediaOpened: true, seekPending: false, guardTargetSec: 16.0, currentPosSec: 15.8, nowUtc: t0.AddMilliseconds(150), guardUntilUtc: until));

        // Releases once deadline expires even if keyframe drifted farther than tolerance.
        Assert.False(PodcastWorkspaceBuilder.ShouldHoldExternalSeekGuard(
            mediaOpened: true, seekPending: true, guardTargetSec: 16.0, currentPosSec: 14.0, nowUtc: until.AddMilliseconds(1), guardUntilUtc: until));
    }

    [Fact]
    public void OneDriveCoreProtocolAndUploadRanges_ValidateUrlsErrorsAndChunking()
    {
        Assert.Equal(
            "a1b2c3d4-e5f6-4789-abcd-0123456789ef",
            YuyueCoreMethods.OnedriveNormalizeClientId("  A1B2C3D4-E5F6-4789-ABCD-0123456789EF "));
        Assert.Null(YuyueCoreMethods.OnedriveNormalizeClientId("$(ONEDRIVE_CLIENT_ID)"));
        Assert.Equal(
            "77196afa-1b5d-42db-aea4-fa564c8161c7",
            YuyueCoreMethods.OnedriveNormalizeClientId(SyncService.BuiltInOneDriveClientId));

        string authUrl = YuyueCoreMethods.OnedriveAuthorizeUrl(
            "11111111-2222-3333-4444-555555555555",
            "http://localhost:54321",
            "pkce-challenge",
            "state-xyz");
        Assert.Contains("Files.ReadWrite.AppFolder", authUrl);
        Assert.Contains("offline_access", authUrl);
        Assert.Contains("code_challenge_method=S256", authUrl);

        string itemUrl = YuyueCoreMethods.OnedriveItemUrl("dev:1.yuyue-sync.json", "/content");
        Assert.EndsWith("/me/drive/special/approot:/dev%3A1.yuyue-sync.json:/content", itemUrl);
        Assert.Contains("/me/drive/special/approot/children?", YuyueCoreMethods.OnedriveChildrenUrl(null));

        string listJson = """
            {
              "value": [
                { "id": "d1", "name": "Nested", "folder": { "childCount": 1 } },
                {
                  "id": "f1",
                  "name": "devA.yuyue-sync.json",
                  "eTag": "\"etagA\"",
                  "size": 88,
                  "lastModifiedDateTime": "2026-12-25T02:00:00Z",
                  "file": { "hashes": { "quickXorHash": "hashA" } }
                }
              ],
              "@odata.nextLink": "https://graph.microsoft.com/v1.0/me/drive/special/approot/children?$skiptoken=p2"
            }
            """;
        var page = YuyueCoreMethods.OnedriveParseList(listJson);
        Assert.Single(page.Items);
        Assert.Equal("devA.yuyue-sync.json", page.Items[0].Name);
        Assert.Equal("hashA|2026-12-25T02:00:00Z|88", page.Items[0].Tag);
        Assert.Contains("$skiptoken=p2", page.NextLink);

        var ranges = YuyueCoreMethods.OnedriveUploadRanges(5_000_000UL, 3_276_800UL);
        Assert.Equal(2, ranges.Count());
        Assert.Equal("bytes 0-3276799/5000000", ranges[0].ContentRange);
        Assert.Equal("bytes 3276800-4999999/5000000", ranges[1].ContentRange);

        Assert.Equal(
            "https://api.onedrive.com/rup/u1",
            YuyueCoreMethods.OnedriveParseUploadSession("{\"uploadUrl\":\"https://api.onedrive.com/rup/u1\"}"));
        Assert.Equal(
            "reader@outlook.com",
            YuyueCoreMethods.OnedriveParseUserEmail("{\"mail\":\"reader@outlook.com\",\"userPrincipalName\":\"u@live.com\"}"));

        var quotaErr = YuyueCoreMethods.OnedriveParseError(507, "{\"error\":{\"code\":\"quotaLimitExceeded\",\"message\":\"full\"}}");
        Assert.Equal(OneDriveErrorKind.QuotaExceeded, quotaErr.Kind);
        Assert.Contains("空间不足", SyncService.FormatOneDriveError(quotaErr));

        var revokedErr = YuyueCoreMethods.OnedriveParseError(400, "{\"error\":\"invalid_grant\",\"error_description\":\"expired\"}");
        Assert.Equal(OneDriveErrorKind.SignedOut, revokedErr.Kind);
        Assert.Contains("重新登录", SyncService.FormatOneDriveError(revokedErr));
    }

    [Fact]
    public void PodcastUnsubscribe_PreservesSavedEpisodesAndSupportsUndo()
    {
        string dir = Path.Combine(Path.GetTempPath(), "yuyue-pod-unsub-win-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            using var core = YuyueCore.Open(dir, "TestWin", "windows");
            const string rss = """
                <?xml version="1.0" encoding="UTF-8"?>
                <rss version="2.0"><channel>
                  <title>Win Test Show</title>
                  <description>Desc</description>
                  <item><guid>ep-1</guid><title>Ep 1</title><enclosure url="https://example.com/1.mp3" type="audio/mpeg"/></item>
                  <item><guid>ep-2</guid><title>Ep 2</title><enclosure url="https://example.com/2.mp3" type="audio/mpeg"/></item>
                </channel></rss>
                """;
            var feed = YuyueCoreMethods.ParsePodcastRss(rss);
            var ch = core.PodcastUpsertChannelFromFeed("https://example.com/feed.xml", feed, true);
            var issues = core.PodcastIssues(null);
            Assert.Equal(2, issues.Length);

            var savedEp = issues.First(i => i.Title == "Ep 1");
            core.PodcastSetPlacement(savedEp.Id, PodcastPlacement.Archive);

            var impact = core.PodcastUnsubscribeImpact(ch.Id);
            Assert.Equal(2u, impact.TotalEpisodes);
            Assert.Equal(1u, impact.KeptSavedEpisodes);
            Assert.Equal(1u, impact.RemovableEpisodes);

            var receipt = core.PodcastUnsubscribeChannel(ch.Id, true);
            Assert.Empty(core.PodcastChannels());
            var remaining = core.PodcastIssues(null);
            Assert.Single(remaining);
            Assert.Equal(savedEp.Id, remaining[0].Id);

            core.PodcastRestoreChannel(receipt.ChannelId, receipt.RemovedIssueIds);
            Assert.Single(core.PodcastChannels());
            Assert.Equal(2, core.PodcastIssues(null).Length);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch { }
        }
    }
}
