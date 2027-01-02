using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Xunit;
using Yuyue.Core;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class CompanionAndCloudVoiceTests : IDisposable
{
    private readonly string _tempDir;

    public CompanionAndCloudVoiceTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"yuyue-waveb-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void NarratorsAreIndependentAcrossBookLanguages()
    {
        var prefs = new DevicePrefs { VoiceId = "zh", VoiceIdEn = "en" };
        prefs.SetVoiceForLanguage("ja-JP", "nanami");
        prefs.SetVoiceForLanguage("fr_FR", "denise");
        prefs.SetVoiceForLanguage("de-DE", "katja");
        prefs.SetVoiceForLanguage("ko-KR", "sunhi");
        prefs.SetVoiceForLanguage("es-ES", "elvira");
        Assert.Equal("nanami", prefs.GetVoiceForLanguage("ja"));
        Assert.Equal("denise", prefs.GetVoiceForLanguage("fr-CA"));
        Assert.Equal("katja", prefs.GetVoiceForLanguage("de"));
        Assert.Equal("sunhi", prefs.GetVoiceForLanguage("ko"));
        Assert.Equal("elvira", prefs.GetVoiceForLanguage("es-MX"));
        Assert.Equal("zh", prefs.GetVoiceForLanguage("zh-CN"));
        Assert.Equal("en", prefs.GetVoiceForLanguage("en-GB"));
        Assert.Equal("", prefs.GetVoiceForLanguage("it-IT"));

        // ClearVoicesMatching clears every language slot pointing to a disconnected provider
        prefs.SetVoiceForLanguage("de", "cloud.local.katja");
        prefs.SetVoiceForLanguage("ko", "cloud.local.sunhi");
        prefs.ClearVoicesMatching(v => v.StartsWith("cloud.local.", StringComparison.OrdinalIgnoreCase));
        Assert.Equal("", prefs.GetVoiceForLanguage("de"));
        Assert.Equal("", prefs.GetVoiceForLanguage("ko"));
        Assert.Equal("zh", prefs.GetVoiceForLanguage("zh-CN"));
    }

    [Fact]
    public void CustomTtsAdvancedParams_BuildBodyValidatesJsonAndInvalidatesCacheKey()
    {
        Assert.True(CloudVoiceService.TryValidateJsonObject("", out _));
        Assert.True(CloudVoiceService.TryValidateJsonObject("{\"speed\": 1.1}", out _));
        Assert.False(CloudVoiceService.TryValidateJsonObject("[1, 2]", out string? arrErr));
        Assert.Equal("附加 JSON 参数格式有误，需为 JSON 对象", arrErr);
        Assert.False(CloudVoiceService.TryValidateJsonObject("{bad", out string? badErr));
        Assert.Equal("附加 JSON 参数格式有误，需为 JSON 对象", badErr);

        var adv = new CustomTtsAdvancedParams
        {
            ResponseFormat = "mp3",
            LanguageParamMode = "auto",
            DefaultInstructions = "calm narrator",
            ExtraBodyJson = "{\"speed\": 1.15, \"input\": \"SHOULD_NOT_OVERWRITE\"}",
            CustomHeadersJson = "{\"X-Test-Header\": \"abc\"}",
        };
        string bodyJson = CloudVoiceService.BuildLocalCustomBodyJson(
            "kokoro", "v1", "Hello world", "ja-JP", new CloudVoiceActing(), adv);
        using var doc = JsonDocument.Parse(bodyJson);
        Assert.Equal("kokoro", doc.RootElement.GetProperty("model").GetString());
        Assert.Equal("v1", doc.RootElement.GetProperty("voice").GetString());
        Assert.Equal("Hello world", doc.RootElement.GetProperty("input").GetString());
        Assert.Equal("mp3", doc.RootElement.GetProperty("response_format").GetString());
        Assert.Equal("ja", doc.RootElement.GetProperty("language").GetString());
        Assert.Equal("calm narrator", doc.RootElement.GetProperty("instructions").GetString());
        Assert.Equal(1.15, doc.RootElement.GetProperty("speed").GetDouble(), 3);

        var headers = CloudVoiceService.ParseCustomHeaders(adv.CustomHeadersJson);
        Assert.Equal("abc", headers["X-Test-Header"]);

        string sig1 = CloudVoiceService.ComputeCustomParamsSignature(adv, "http://127.0.0.1:8000/v1", "kokoro", "ja-JP");
        string sig2 = CloudVoiceService.ComputeCustomParamsSignature(adv, "http://127.0.0.1:8000/v1", "kokoro", "fr-FR");
        Assert.Equal(16, sig1.Length);
        Assert.NotEqual(sig1, sig2);
    }

    [Fact]
    public void Tier2CloudCustomAndAdvancedParams_ClassifiesTiersMergesJsonAndInvalidatesCache()
    {
        CloudTtsProvider[] tier2 =
        [
            CloudTtsProvider.OpenAi,
            CloudTtsProvider.MiniMax,
            CloudTtsProvider.DashScope,
            CloudTtsProvider.Volcengine,
            CloudTtsProvider.SiliconFlow,
            CloudTtsProvider.ElevenLabs,
            CloudTtsProvider.Gemini,
            CloudTtsProvider.Moss,
            CloudTtsProvider.Xiaomi,
        ];
        foreach (var p in tier2)
            Assert.True(CloudVoiceService.SupportsCloudCustomAndAdvanced(p));

        CloudTtsProvider[] nonTier2 =
        [
            CloudTtsProvider.Fish,
            CloudTtsProvider.Edge,
            CloudTtsProvider.Free,
            CloudTtsProvider.Azure,
            CloudTtsProvider.Deepgram,
            CloudTtsProvider.VoiceStudio,
            CloudTtsProvider.Voicebox,
            CloudTtsProvider.MlxAudio,
            CloudTtsProvider.Speaches,
            CloudTtsProvider.Local,
        ];
        foreach (var p in nonTier2)
            Assert.False(CloudVoiceService.SupportsCloudCustomAndAdvanced(p));

        // IsDefault & MergeInstructions
        Assert.True(new CustomTtsAdvancedParams().IsDefault);
        Assert.False(new CustomTtsAdvancedParams { ModelOverride = "custom-model" }.IsDefault);
        Assert.False(new CustomTtsAdvancedParams { DefaultInstructions = "warm tone" }.IsDefault);
        Assert.False(new CustomTtsAdvancedParams { ExtraBodyJson = "{\"speed\":1.1}" }.IsDefault);
        Assert.Equal("", CloudVoiceService.MergeInstructions(" ", null));
        Assert.Equal("warm", CloudVoiceService.MergeInstructions(" warm ", ""));
        Assert.Equal("whisper", CloudVoiceService.MergeInstructions("", " whisper "));
        Assert.Equal("warm", CloudVoiceService.MergeInstructions("warm", "WARM"));
        Assert.Equal("warm; whisper", CloudVoiceService.MergeInstructions("warm", "whisper"));

        // ApplyCloudExtraJson enforces protected keys case-insensitively
        var probeBody = new JsonObject { ["input"] = "original", ["voice"] = "alloy" };
        CloudVoiceService.ApplyCloudExtraJson(probeBody, "{\"INPUT\":\"bad\",\"voice\":\"bad\",\"speed\":1.25}", "input", "voice");
        Assert.Equal("original", probeBody["input"]?.GetValue<string>());
        Assert.Equal("alloy", probeBody["voice"]?.GetValue<string>());
        Assert.Equal(1.25, probeBody["speed"]!.GetValue<double>(), 3);

        var act = new CloudVoiceActing(Emotion: "happy", Instruction: "excited", PrevContext: "前文");
        var adv = new CustomTtsAdvancedParams
        {
            ModelOverride = "override-v2",
            DefaultInstructions = "calm narrator",
            ExtraBodyJson = "{\"speed\":1.2,\"input\":\"HACK\",\"voice\":\"HACK\",\"text\":\"HACK\",\"stream\":true,\"output_format\":\"url\",\"contents\":[],\"messages\":[],\"audio\":{},\"app\":{},\"user\":{}}",
        };

        // 1. OpenAI
        var openai = CloudVoiceService.BuildOpenAiRequestBody("nova", "hello", act, adv);
        Assert.Equal("override-v2", openai["model"]?.GetValue<string>());
        Assert.Equal("nova", openai["voice"]?.GetValue<string>());
        Assert.Equal("hello", openai["input"]?.GetValue<string>());
        Assert.Equal("calm narrator; excited", openai["instructions"]?.GetValue<string>());
        Assert.Equal(1.2, openai["speed"]!.GetValue<double>(), 3);

        // 2. Moss
        var moss = CloudVoiceService.BuildMossRequestBody("moss-tts-2.0-pro", "v_moss", "你好", act, adv);
        Assert.Equal("override-v2", moss["model"]?.GetValue<string>());
        Assert.Equal("v_moss", moss["voice"]?.GetValue<string>());
        Assert.Equal("你好", moss["input"]?.GetValue<string>());
        Assert.Equal("calm narrator; excited", moss["instructions"]?.GetValue<string>());
        Assert.Equal(1.2, moss["speed"]!.GetValue<double>(), 3);

        // 3. SiliconFlow
        var sf = CloudVoiceService.BuildSiliconFlowRequestBody("FunAudioLLM/CosyVoice2-0.5B|alex", "hi", adv);
        Assert.Equal("override-v2", sf["model"]?.GetValue<string>());
        Assert.Equal("alex", sf["voice"]?.GetValue<string>());
        Assert.Equal("hi", sf["input"]?.GetValue<string>());
        Assert.Equal(1.2, sf["speed"]!.GetValue<double>(), 3);

        // 4. DashScope
        var dash = CloudVoiceService.BuildDashScopeRequestBody("Cherry", "你好", act, adv);
        Assert.Equal("override-v2", dash["model"]?.GetValue<string>());
        Assert.Equal("你好", dash["input"]?["text"]?.GetValue<string>());
        Assert.Equal("calm narrator; excited", dash["input"]?["instructions"]?.GetValue<string>());
        Assert.Equal(1.2, dash["speed"]!.GetValue<double>(), 3);

        // 5. MiniMax
        var mm = CloudVoiceService.BuildMiniMaxRequestBody("male-qn", "你好", act, adv);
        Assert.Equal("override-v2", mm["model"]?.GetValue<string>());
        Assert.Equal("你好", mm["text"]?.GetValue<string>());
        Assert.False(mm["stream"]!.GetValue<bool>());
        Assert.Equal("hex", mm["output_format"]?.GetValue<string>());
        Assert.Equal(1.2, mm["speed"]!.GetValue<double>(), 3);

        // 6. ElevenLabs
        var el = CloudVoiceService.BuildElevenLabsRequestBody("hello", act, adv);
        Assert.Equal("override-v2", el["model_id"]?.GetValue<string>());
        Assert.Equal("hello", el["text"]?.GetValue<string>());
        Assert.Equal(1.2, el["speed"]!.GetValue<double>(), 3);

        // 7. Gemini
        var (gemModel, gemBody) = CloudVoiceService.BuildGeminiRequestBody("gemini-3.8-flash-tts", "Kore", "hello", act, adv);
        Assert.Equal("override-v2", gemModel);
        string gemPrompt = gemBody["contents"]![0]!["parts"]![0]!["text"]!.GetValue<string>();
        Assert.Contains("calm narrator; excited", gemPrompt, StringComparison.Ordinal);
        Assert.Contains("hello", gemPrompt, StringComparison.Ordinal);
        Assert.Equal(1.2, gemBody["speed"]!.GetValue<double>(), 3);

        // 8. Xiaomi
        var xm = CloudVoiceService.BuildXiaomiRequestBody("冰糖", "你好", act, adv);
        Assert.Equal("override-v2", xm["model"]?.GetValue<string>());
        Assert.Equal("冰糖", xm["audio"]?["voice"]?.GetValue<string>());
        Assert.Contains("calm narrator; excited", xm["messages"]![0]!["content"]!.GetValue<string>(), StringComparison.Ordinal);
        Assert.Equal("你好", xm["messages"]![1]!["content"]!.GetValue<string>());
        Assert.Equal(1.2, xm["speed"]!.GetValue<double>(), 3);

        // 9. Volcengine (v3 + v1)
        var (volcRes, volcV3) = CloudVoiceService.BuildVolcengineV3RequestBody("", "BV700_V2_streaming", "你好", act, adv);
        Assert.Equal("override-v2", volcRes);
        Assert.Equal("你好", volcV3["req_params"]?["text"]?.GetValue<string>());
        Assert.Contains("calm narrator; excited", volcV3["req_params"]?["additions"]?.GetValue<string>() ?? "", StringComparison.Ordinal);
        Assert.Equal(1.2, volcV3["req_params"]?["speed"]!.GetValue<double>() ?? 0, 3);

        var volcV1 = CloudVoiceService.BuildVolcengineV1RequestBody("app1", "tok1", "BV700_V2_streaming", "你好", act, adv);
        Assert.Equal("你好", volcV1["request"]?["text"]?.GetValue<string>());
        Assert.Equal("app1", volcV1["app"]?["appid"]?.GetValue<string>());
        Assert.Contains("calm narrator; excited", volcV1["request"]?["extra_param"]?.GetValue<string>() ?? "", StringComparison.Ordinal);
        Assert.Equal(1.2, volcV1["request"]?["speed"]!.GetValue<double>() ?? 0, 3);

        // Cache invalidation via deterministic SHA-256 signature
        Assert.Equal("", CloudVoiceService.ComputeTier2CacheTag(CloudTtsProvider.OpenAi, new CustomTtsAdvancedParams()));
        Assert.Equal("", CloudVoiceService.ComputeTier2CacheTag(CloudTtsProvider.Edge, adv));
        string tagA = CloudVoiceService.ComputeTier2CacheTag(CloudTtsProvider.OpenAi, adv);
        string tagASame = CloudVoiceService.ComputeTier2CacheTag(CloudTtsProvider.OpenAi, adv);
        string tagB = CloudVoiceService.ComputeTier2CacheTag(CloudTtsProvider.OpenAi, new CustomTtsAdvancedParams
        {
            ModelOverride = "override-v3",
            DefaultInstructions = adv.DefaultInstructions,
            ExtraBodyJson = adv.ExtraBodyJson,
        });
        string tagC = CloudVoiceService.ComputeTier2CacheTag(CloudTtsProvider.OpenAi, new CustomTtsAdvancedParams
        {
            ModelOverride = adv.ModelOverride,
            DefaultInstructions = "energetic",
            ExtraBodyJson = adv.ExtraBodyJson,
        });
        Assert.Equal(16, tagA.Length);
        Assert.Equal(tagA, tagASame);
        Assert.NotEqual(tagA, tagB);
        Assert.NotEqual(tagA, tagC);
    }

    [Fact]
    public void ExtraParamRowsHeadersAndCurlParser_RoundTripAndFilterProtectedKeys()
    {
        // Type inference (Auto + forced types)
        var (lBoolT, nBoolT) = CloudVoiceService.InferExtraParamValue("true", ExtraParamValueType.Auto);
        Assert.Equal("布尔", lBoolT);
        Assert.True(nBoolT.GetValue<bool>());

        var (lBoolF, nBoolF) = CloudVoiceService.InferExtraParamValue("FALSE", ExtraParamValueType.Auto);
        Assert.Equal("布尔", lBoolF);
        Assert.False(nBoolF.GetValue<bool>());

        var (lInt, nInt) = CloudVoiceService.InferExtraParamValue("42", ExtraParamValueType.Auto);
        Assert.Equal("数字", lInt);
        Assert.Equal(42L, nInt.GetValue<long>());

        var (lDbl, nDbl) = CloudVoiceService.InferExtraParamValue("1.25", ExtraParamValueType.Auto);
        Assert.Equal("数字", lDbl);
        Assert.Equal(1.25, nDbl.GetValue<double>(), 3);

        var (lObj, nObj) = CloudVoiceService.InferExtraParamValue("{\"a\":1}", ExtraParamValueType.Auto);
        Assert.Equal("JSON", lObj);
        Assert.Equal(1, nObj["a"]!.GetValue<int>());

        var (lArr, nArr) = CloudVoiceService.InferExtraParamValue("[1,2]", ExtraParamValueType.Auto);
        Assert.Equal("JSON", lArr);
        Assert.Equal(2, nArr.AsArray().Count);

        var (lStr, nStr) = CloudVoiceService.InferExtraParamValue("warm", ExtraParamValueType.Auto);
        Assert.Equal("文本", lStr);
        Assert.Equal("warm", nStr.GetValue<string>());

        var (lForcedStr, nForcedStr) = CloudVoiceService.InferExtraParamValue("1.25", ExtraParamValueType.String);
        Assert.Equal("文本", lForcedStr);
        Assert.Equal("1.25", nForcedStr.GetValue<string>());

        var (lBadNum, nBadNum) = CloudVoiceService.InferExtraParamValue("abc", ExtraParamValueType.Number);
        Assert.Equal("文本", lBadNum);
        Assert.Equal("abc", nBadNum.GetValue<string>());

        // Lossless ExtraParamRow round-trip (preserving stringified numbers/booleans and nested JSON)
        Assert.Empty(CloudVoiceService.ParseExtraParamRows("  ")!);
        Assert.Null(CloudVoiceService.ParseExtraParamRows("{invalid"));
        Assert.Null(CloudVoiceService.ParseExtraParamRows("[1,2]"));

        const string srcJson = """{"speed":1.2,"seed":42,"stream_hint":true,"tag":"1.0","flag_str":"true","nested":{"a":1},"note":"温和旁白"}""";
        var parsedRows = CloudVoiceService.ParseExtraParamRows(srcJson);
        Assert.NotNull(parsedRows);
        Assert.Equal(7, parsedRows!.Count);
        Assert.Equal(ExtraParamValueType.String, parsedRows.First(r => r.Key == "tag").ValueType);
        Assert.Equal(ExtraParamValueType.String, parsedRows.First(r => r.Key == "flag_str").ValueType);

        string reEncoded = CloudVoiceService.EncodeExtraParamRows(parsedRows);
        using (var rtDoc = JsonDocument.Parse(reEncoded))
        {
            Assert.Equal(1.2, rtDoc.RootElement.GetProperty("speed").GetDouble(), 3);
            Assert.Equal(42, rtDoc.RootElement.GetProperty("seed").GetInt64());
            Assert.True(rtDoc.RootElement.GetProperty("stream_hint").GetBoolean());
            Assert.Equal(JsonValueKind.String, rtDoc.RootElement.GetProperty("tag").ValueKind);
            Assert.Equal("1.0", rtDoc.RootElement.GetProperty("tag").GetString());
            Assert.Equal(JsonValueKind.String, rtDoc.RootElement.GetProperty("flag_str").ValueKind);
            Assert.Equal("true", rtDoc.RootElement.GetProperty("flag_str").GetString());
            Assert.Equal(1, rtDoc.RootElement.GetProperty("nested").GetProperty("a").GetInt32());
            Assert.Equal("温和旁白", rtDoc.RootElement.GetProperty("note").GetString());
        }
        Assert.Equal("", CloudVoiceService.EncodeExtraParamRows([new ExtraParamRow { Key = "  ", Value = "x" }]));

        // HeaderRows round-trip
        var hRows = CloudVoiceService.ParseHeaderRows("""{"X-API-Key":"sec123","X-Org":"yuyue"}""");
        Assert.Equal(2, hRows.Count);
        hRows.Add(new HeaderRow { Key = "   ", Value = "ignored" });
        hRows.Add(new HeaderRow { Key = "X-Empty", Value = "" });
        string encodedHeaders = CloudVoiceService.EncodeHeaderRows(hRows);
        using (var hDoc = JsonDocument.Parse(encodedHeaders))
        {
            Assert.Equal("sec123", hDoc.RootElement.GetProperty("X-API-Key").GetString());
            Assert.Equal("yuyue", hDoc.RootElement.GetProperty("X-Org").GetString());
            Assert.False(hDoc.RootElement.TryGetProperty("X-Empty", out _));
        }

        // Capabilities & presets
        Assert.True(CloudVoiceService.SupportsCloudInstructions(CloudTtsProvider.OpenAi));
        Assert.True(CloudVoiceService.SupportsCloudInstructions(CloudTtsProvider.Volcengine));
        Assert.False(CloudVoiceService.SupportsCloudInstructions(CloudTtsProvider.MiniMax));
        Assert.False(CloudVoiceService.SupportsCloudInstructions(CloudTtsProvider.ElevenLabs));
        Assert.Equal("gpt-4o-mini-tts", CloudVoiceService.GetModelPresets(CloudTtsProvider.OpenAi)[0]);
        Assert.Empty(CloudVoiceService.GetModelPresets(CloudTtsProvider.Local));
        Assert.Contains("INPUT", CloudVoiceService.GetProtectedExtraKeys(CloudTtsProvider.OpenAi));
        Assert.Contains("output_format", CloudVoiceService.GetProtectedExtraKeys(CloudTtsProvider.MiniMax));

        // ParseCurlOrJson: multiline cURL for Local provider
        const string curlSample = """
            curl -X POST http://127.0.0.1:8000/v1/audio/speech \
              -H "Content-Type: application/json" \
              -H "Authorization: Bearer sk-secret" \
              -H "X-API-Key: local-key" \
              --header='X-Tenant: studio' \
              -d '{"model":"kokoro-v2","voice":"af_heart","input":"hello","instructions":"calm tone","response_format":"mp3","speed":1.15,"top_p":0.9}'
            """;
        var localParsed = CloudVoiceService.ParseCurlOrJson(curlSample, CloudTtsProvider.Local);
        Assert.NotNull(localParsed);
        Assert.Equal("kokoro-v2", localParsed!.ModelOverride);
        Assert.Equal("calm tone", localParsed.Instructions);
        Assert.Equal("mp3", localParsed.ResponseFormat);
        Assert.Equal(2, localParsed.Headers.Count);
        Assert.Contains(localParsed.Headers, h => h.Key == "X-API-Key" && h.Value == "local-key");
        Assert.Contains(localParsed.Headers, h => h.Key == "X-Tenant" && h.Value == "studio");
        Assert.DoesNotContain(localParsed.Headers, h => h.Key.Equals("Authorization", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(localParsed.Headers, h => h.Key.Equals("Content-Type", StringComparison.OrdinalIgnoreCase));
        Assert.Equal(2, localParsed.ExtraRows.Count);
        Assert.Contains(localParsed.ExtraRows, r => r.Key == "speed" && r.Value == "1.15");
        Assert.Contains(localParsed.ExtraRows, r => r.Key == "top_p" && r.Value == "0.9");

        // ParseCurlOrJson: same cURL for OpenAI ignores headers & response_format extraction (keeps response_format in ExtraRows)
        var openAiParsed = CloudVoiceService.ParseCurlOrJson(curlSample, CloudTtsProvider.OpenAi);
        Assert.NotNull(openAiParsed);
        Assert.Equal("kokoro-v2", openAiParsed!.ModelOverride);
        Assert.Equal("calm tone", openAiParsed.Instructions);
        Assert.Null(openAiParsed.ResponseFormat);
        Assert.Empty(openAiParsed.Headers);
        Assert.Contains(openAiParsed.ExtraRows, r => r.Key == "response_format" && r.Value == "mp3");
        Assert.DoesNotContain(openAiParsed.ExtraRows, r => r.Key is "input" or "voice");

        // ParseCurlOrJson: bare JSON for MiniMax filters protected keys & does not extract instructions
        var mmParsed = CloudVoiceService.ParseCurlOrJson(
            """{"model":"speech-2.8-turbo","text":"skip","stream":true,"output_format":"url","language_boost":"Chinese"}""",
            CloudTtsProvider.MiniMax);
        Assert.NotNull(mmParsed);
        Assert.Equal("speech-2.8-turbo", mmParsed!.ModelOverride);
        Assert.Null(mmParsed.Instructions);
        Assert.Single(mmParsed.ExtraRows);
        Assert.Equal("language_boost", mmParsed.ExtraRows[0].Key);

        // ParseCurlOrJson: ElevenLabs model_id + bare JSON headers for Local
        var elParsed = CloudVoiceService.ParseCurlOrJson("""{"model_id":"eleven_v3","text":"skip","seed":7}""", CloudTtsProvider.ElevenLabs);
        Assert.NotNull(elParsed);
        Assert.Equal("eleven_v3", elParsed!.ModelOverride);
        Assert.Single(elParsed.ExtraRows);
        Assert.Equal("seed", elParsed.ExtraRows[0].Key);

        var bareHeadersLocal = CloudVoiceService.ParseCurlOrJson("""{"headers":{"X-Custom":"v1","Authorization":"ignored"},"speed":1.1}""", CloudTtsProvider.Local);
        Assert.NotNull(bareHeadersLocal);
        Assert.Single(bareHeadersLocal!.Headers);
        Assert.Equal("X-Custom", bareHeadersLocal.Headers[0].Key);
        Assert.Single(bareHeadersLocal.ExtraRows);

        // ParseCurlOrJson: invalid inputs return null
        Assert.Null(CloudVoiceService.ParseCurlOrJson("", CloudTtsProvider.OpenAi));
        Assert.Null(CloudVoiceService.ParseCurlOrJson("not json", CloudTtsProvider.OpenAi));
        Assert.Null(CloudVoiceService.ParseCurlOrJson("[1,2,3]", CloudTtsProvider.OpenAi));
        Assert.Null(CloudVoiceService.ParseCurlOrJson("curl https://example.com", CloudTtsProvider.OpenAi));
        Assert.Null(CloudVoiceService.ParseCurlOrJson("curl -d '{bad'", CloudTtsProvider.Local));
    }

    [Fact]
    public void CompanionUsageLedger_Persists30DaysAndEnforcesLlmAndTtsCaps()
    {
        long llmCap = 10_000;
        long ttsCap = 1_000;
        var ledger = new CompanionUsageLedger(_tempDir, () => llmCap, () => ttsCap);

        ledger.CheckLlmBudget(paid: true);
        ledger.RecordLlm(input: 3_000, output: 1_000, cached: 4_000, paid: true, source: UsageSource.Drama);
        ledger.RecordLlm(input: 1_500, output: 500, cached: 0, paid: true, source: UsageSource.Companion);

        // Total today = 10_000 >= llmCap -> paid call throws, free local call passes
        Assert.Throws<BudgetExceededException>(() => ledger.CheckLlmBudget(paid: true));
        ledger.CheckLlmBudget(paid: false);

        // Reload fresh instance from disk and verify snapshot & cache hit rate
        var reloaded = new CompanionUsageLedger(_tempDir, () => 0, () => ttsCap);
        var snap = reloaded.Snapshot30Days();
        Assert.Equal(10_000, snap.TotalTokens);
        Assert.Equal(4_000, snap.CachedInputTokens);
        Assert.Equal(4_500, snap.MissInputTokens);
        Assert.Equal(1_500, snap.OutputTokens);
        Assert.NotNull(snap.CacheHitRate);
        Assert.InRange(snap.CacheHitRate!.Value, 0.47, 0.48);
        Assert.Equal(UsageSource.Drama, snap.Sources[0].Source);

        // TTS cache hits do not consume budget; live synthesis does
        reloaded.RecordTts(chars: 5_000, cached: true);
        reloaded.CheckTtsBudget(800);
        reloaded.RecordTts(chars: 800, cached: false);
        Assert.Throws<BudgetExceededException>(() => reloaded.CheckTtsBudget(300));

        Assert.Equal("50 万", CompanionUsageLedger.FormatCount(500_000));
        Assert.Equal("1.5K", CompanionUsageLedger.FormatCount(1_500));
    }

    [Fact]
    public void CloudVoiceService_ParsesAll19ProvidersAndEndpointsAndEvictsLruCache()
    {
        Assert.Equal(19, CloudVoiceService.AllProviders.Length);
        Assert.False(CloudVoiceService.IsPaidCloud(CloudTtsProvider.Edge));
        Assert.False(CloudVoiceService.NeedsKey(CloudTtsProvider.Edge));
        Assert.False(CloudVoiceService.IsPaidCloud(CloudTtsProvider.Free));
        Assert.False(CloudVoiceService.NeedsKey(CloudTtsProvider.Free));
        foreach (var p in CloudVoiceService.AllProviders)
        {
            string fullId = $"cloud.{CloudVoiceEntry.ProviderKey(p)}.sample_voice";
            Assert.True(CloudVoiceService.TryParseFullId(fullId, out var parsed, out var vid));
            Assert.Equal(p, parsed);
            Assert.Equal("sample_voice", vid);
        }

        Assert.Equal("http://127.0.0.1:3900/v1/audio/speech", CloudVoiceService.SpeechEndpoint("http://127.0.0.1:3900"));
        Assert.Equal("http://127.0.0.1:8000/v1/audio/speech", CloudVoiceService.SpeechEndpoint("http://127.0.0.1:8000/v1/"));
        Assert.Equal("http://127.0.0.1:8000/v1", CloudVoiceService.NormalizedBaseV1("http://127.0.0.1:8000/v1/audio/speech"));

        var sf1 = CloudVoiceService.SplitSiliconFlowVoice("FunAudioLLM/CosyVoice2-0.5B|speech:myclone");
        Assert.Equal("FunAudioLLM/CosyVoice2-0.5B", sf1.Model);
        Assert.Equal("speech:myclone", sf1.Voice);

        Assert.Equal("sad", CloudVoiceService.MiniMaxEmotion(new CloudVoiceActing("悲伤低沉", Emotion: "sad")));
        Assert.Null(CloudVoiceService.MiniMaxEmotion(new CloudVoiceActing("带点冷笑、叹气")));
        Assert.Equal("wav", CloudVoiceService.SniffExt([(byte)'R', (byte)'I', (byte)'F', (byte)'F'], "mp3"));
        Assert.Equal("mp3", CloudVoiceService.SniffExt([(byte)'I', (byte)'D', (byte)'3', 0x03], "wav"));

        // LocalVoiceProbe JSON parser
        using var doc = JsonDocument.Parse("""{"voices":[{"id":"af_heart","name":"Heart"},{"voice_id":"zm_yunjian","name":"云健","gender":"male"}]}""");
        var voices = LocalVoiceProbe.ParseVoices(doc.RootElement);
        Assert.Equal(2, voices.Count);
        Assert.Equal("female", voices[0].Gender);
        Assert.Equal("male", voices[1].Gender);

        // 300 MB LRU cache trimmer (tested with a tiny 1 KB cap)
        string cacheDir = Path.Combine(_tempDir, "tts-cache");
        Directory.CreateDirectory(cacheDir);
        for (int i = 0; i < 4; i++)
        {
            string f = Path.Combine(cacheDir, $"f{i}.wav");
            File.WriteAllBytes(f, new byte[400]);
            File.SetLastWriteTimeUtc(f, DateTime.UtcNow.AddMinutes(-10 + i));
        }
        int removed = CloudVoiceService.TrimCacheDirectoryToCap(cacheDir, 1000);
        Assert.Equal(2, removed);
        Assert.False(File.Exists(Path.Combine(cacheDir, "f0.wav")));
        Assert.False(File.Exists(Path.Combine(cacheDir, "f1.wav")));
        Assert.True(File.Exists(Path.Combine(cacheDir, "f2.wav")));
        Assert.True(File.Exists(Path.Combine(cacheDir, "f3.wav")));
    }

    [Fact]
    public void CloudVoiceService_FishAudioV1TtsEndpointAndLatestModels()
    {
        Assert.Equal("s3-pro", CloudVoiceService.DefaultLocalModel(CloudTtsProvider.Fish));
        Assert.True(CloudVoiceService.IsFishTtsEndpoint("https://api.fish.audio/v1/tts"));
        Assert.True(CloudVoiceService.IsFishTtsEndpoint("https://api.fish.audio/v1/tts/"));
        Assert.True(CloudVoiceService.IsFishTtsEndpoint("https://api.fish.audio"));
        Assert.True(CloudVoiceService.IsFishTtsEndpoint("https://proxy.example.com/v1/tts"));
        Assert.False(CloudVoiceService.IsFishTtsEndpoint("https://api.fish.audio/compat/v1"));
        Assert.False(CloudVoiceService.IsFishTtsEndpoint("https://api.fish.audio/compat/v1/audio/speech"));
        Assert.False(CloudVoiceService.IsFishTtsEndpoint("http://127.0.0.1:8000/v1"));

        Assert.Equal("https://api.fish.audio", CloudVoiceService.FishOrigin("https://api.fish.audio/v1/tts/"));
        Assert.Equal("https://proxy.example.com", CloudVoiceService.FishOrigin("https://proxy.example.com/v1/tts?foo=1"));
        Assert.Equal("https://api.fish.audio/v1/tts", CloudVoiceService.NormalizedBaseV1("https://api.fish.audio/v1/tts"));
        Assert.Equal("https://api.fish.audio/v1/tts", CloudVoiceService.SpeechEndpoint("https://api.fish.audio/v1/tts"));
        Assert.Equal("https://api.fish.audio/compat/v1/audio/speech", CloudVoiceService.SpeechEndpoint("https://api.fish.audio/compat/v1"));

        Assert.Equal("s3-pro", CloudVoiceService.NormalizeFishTtsModel(""));
        Assert.Equal("s3-pro", CloudVoiceService.NormalizeFishTtsModel("fish-audio/s3-pro"));
        Assert.Equal("s3-pro-free", CloudVoiceService.NormalizeFishTtsModel("fish-audio/s3-pro:free"));
        Assert.Equal("drama-3", CloudVoiceService.NormalizeFishTtsModel("drama-3"));

        const string catalogJson = """
            {"data":[
              {"id":"s1"},
              {"id":"fish-audio/s3-pro"},
              {"id":"fish-audio/s3-pro:free"},
              {"id":"fish-audio/s4-pro"},
              {"id":"transcribe-2-pro"},
              {"id":"voice-design-1"},
              {"id":"live3"}
            ]}
            """;
        var parsed = CloudVoiceService.ParseFishCatalogModels(catalogJson);
        Assert.Equal(["s1", "s3-pro", "s3-pro-free", "s4-pro"], parsed);
        var merged = CloudVoiceService.MergedFishModels(parsed);
        Assert.Equal("s4-pro", merged[0]);
        Assert.Contains("s3-pro", merged);
        Assert.Contains("drama-3", merged);
        Assert.Single(merged, m => m == "s3-pro");

        const string voicesJson = """
            {"items":[
              {"_id":"v1","title":"温柔女声","type":"tts","state":"trained","tags":["female","zh"]},
              {"_id":"v2","title":"Singing","type":"svc","state":"trained"},
              {"_id":"v3","title":"Broken","type":"tts","state":"failed"}
            ]}
            """;
        var owned = CloudVoiceService.ParseFishVoiceItems(voicesJson, owned: true);
        Assert.Single(owned);
        Assert.Equal("v1", owned[0][0]);
        Assert.Equal("温柔女声 · 我的音色", owned[0][1]);
        Assert.Equal("", owned[0][3]);
    }

    [Fact]
    public void CloudVoiceService_FishAudioReferenceIdExtractionPaginationAndMerge()
    {
        Assert.Equal("7f92f8afb8ec43bf81429cc1c9199cb1", CloudVoiceService.ExtractFishReferenceId("7f92f8afb8ec43bf81429cc1c9199cb1"));
        Assert.Equal("my_speaker-01", CloudVoiceService.ExtractFishReferenceId("  \"my_speaker-01\"  "));
        Assert.Equal("7f92f8afb8ec43bf81429cc1c9199cb1", CloudVoiceService.ExtractFishReferenceId("reference_id=7f92f8afb8ec43bf81429cc1c9199cb1"));
        Assert.Equal("7f92f8afb8ec43bf81429cc1c9199cb1", CloudVoiceService.ExtractFishReferenceId("https://fish.audio/m/7f92f8afb8ec43bf81429cc1c9199cb1/"));
        Assert.Equal("abc123def456", CloudVoiceService.ExtractFishReferenceId("https://fish.audio/zh-CN/m/abc123def456?from=discovery"));
        Assert.Equal("model_42", CloudVoiceService.ExtractFishReferenceId("https://fish.audio/app/model/model_42"));
        Assert.Equal("m999", CloudVoiceService.ExtractFishReferenceId("https://api.fish.audio/model/m999"));
        Assert.Equal("custom_ref_9", CloudVoiceService.ExtractFishReferenceId("https://example.com/tts?reference_id=custom_ref_9"));
        Assert.Equal("", CloudVoiceService.ExtractFishReferenceId("   "));
        Assert.Equal("", CloudVoiceService.ExtractFishReferenceId("has space id"));
        Assert.Equal("", CloudVoiceService.ExtractFishReferenceId("https://fish.audio/discovery"));

        const string page1Json = """
            {"total":120,"has_more":true,"items":[
              {"_id":"a1","title":"旁白男声","type":"tts","state":"trained"},
              {"_id":"a2","title":"NonTts","type":"svc","state":"trained"}
            ]}
            """;
        var page1 = CloudVoiceService.ParseFishVoicePage(page1Json, owned: false, pageNumber: 1, pageSize: 50);
        Assert.Equal(120, page1.Total);
        Assert.True(page1.HasMore);
        Assert.Single(page1.Items);
        Assert.Equal("a1", page1.Items[0][0]);

        const string page3Json = """
            {"total":120,"items":[{"_id":"a3","title":"清朗女声","type":"tts","state":"trained"}]}
            """;
        var page3 = CloudVoiceService.ParseFishVoicePage(page3Json, owned: false, pageNumber: 3, pageSize: 50);
        Assert.False(page3.HasMore);
        Assert.Equal(120, page3.Total);

        var detail = CloudVoiceService.ParseFishSingleVoiceItem(
            """{"_id":"ref_01","title":"温润书声","type":"tts","state":"trained"}""",
            fallbackId: "fallback");
        Assert.NotNull(detail);
        Assert.Equal("ref_01", detail!.Id);
        Assert.Equal("温润书声", detail.Title);
        Assert.False(detail.RejectedNonTts);

        var nonTts = CloudVoiceService.ParseFishSingleVoiceItem(
            """{"_id":"svc_01","title":"Sing","type":"svc","state":"trained"}""",
            fallbackId: "svc_01");
        Assert.NotNull(nonTts);
        Assert.True(nonTts!.RejectedNonTts);

        var merged = CloudVoiceService.MergeFishVoiceRows(
            custom: [["v2", "我的自定义 V2", "", "", ""], ["c1", "自定义 C1", "", "", ""]],
            catalog: [["default", "Dup", "", "", ""], ["v1", "社区 V1", "", "", ""], ["v2", "社区 V2", "", "", ""]],
            includeDefault: true);
        Assert.Equal(["default", "v2", "c1", "v1"], merged.Select(r => r[0]).ToArray());
        Assert.Equal("我的自定义 V2", merged[1][1]);
    }

    [Fact]
    public void CompanionClient_Utf8SplitFollowUpCitationsAndUsageParsing()
    {
        // Multi-byte UTF-8 boundary snapping must never split mid-CJK character
        string cjk = "人物表：林黛玉、贾宝玉\n正文开始";
        int midByte = Encoding.UTF8.GetByteCount("人物表") + 1; // intentionally mid-char inside '：'
        var split = CompanionClient.SplitUtf8Prefix(cjk, midByte);
        Assert.NotNull(split);
        Assert.Equal(cjk, split!.Value.Prefix + split.Value.Suffix);
        Assert.DoesNotContain('\uFFFD', split.Value.Prefix);
        Assert.DoesNotContain('\uFFFD', split.Value.Suffix);

        // OpenAI / DeepSeek / OpenRouter usage parser
        using var uDoc = JsonDocument.Parse("""{"prompt_tokens":1000,"completion_tokens":200,"prompt_tokens_details":{"cached_tokens":600}}""");
        var u = CompanionClient.ParseOpenAiUsage(uDoc.RootElement);
        Assert.Equal(400, u.Input);
        Assert.Equal(200, u.Output);
        Assert.Equal(600, u.Cached);
    }

    [Fact]
    public void EdgeTtsClient_GeneratesValidSecMsGecV2TokensAndFormatsVoiceNames()
    {
        Assert.Equal(
            "2CD23A2CA0B2595A-F3C846C370E05F9CC83ACC5F995C5F5D87A4D0F14CE8936A0F902E64099E38A2",
            EdgeTtsClient.GenerateSecMsGecV2(1700000000.0));
        Assert.Equal(
            "6D50DDDB91812C33-DD68EFB01898B0750C9797D51A5FF93471DFDAE6888A1039D532CBDCCE54545D",
            EdgeTtsClient.GenerateSecMsGecV2(1760000000.0));
        Assert.Equal(
            "Microsoft Server Speech Text to Speech Voice (zh-CN, XiaoxiaoNeural)",
            EdgeTtsClient.FormatVoiceName("zh-CN-XiaoxiaoNeural"));
        Assert.Equal(
            "Microsoft Server Speech Text to Speech Voice (zh-CN-liaoning, XiaobeiNeural)",
            EdgeTtsClient.FormatVoiceName("zh-CN-liaoning-XiaobeiNeural"));
        Assert.Equal(38, CloudVoiceService.EdgeBuiltinVoices.Length);
        Assert.Equal(2, CloudVoiceService.EdgeBuiltinVoices.Count(v => v.Locale == "fr-FR"));
        Assert.Equal(2, CloudVoiceService.EdgeBuiltinVoices.Count(v => v.Locale == "fr-CA"));
        Assert.Equal(2, CloudVoiceService.EdgeBuiltinVoices.Count(v => v.Locale == "de-DE"));
        Assert.Equal(2, CloudVoiceService.EdgeBuiltinVoices.Count(v => v.Locale == "es-ES"));
        Assert.Equal(2, CloudVoiceService.EdgeBuiltinVoices.Count(v => v.Locale == "ko-KR"));
        Assert.Equal(2, CloudVoiceService.EdgeBuiltinVoices.Count(v => v.Locale == "it-IT"));
        Assert.Equal(2, CloudVoiceService.EdgeBuiltinVoices.Count(v => v.Locale == "pt-BR"));
        Assert.Equal(2, CloudVoiceService.EdgeBuiltinVoices.Count(v => v.Locale == "ru-RU"));
    }

    [Fact]
    public void CompanionPromptsHelper_PreservesLongBodiesTitlesAndSelectionActions()
    {
        var prefs = new DevicePrefs();
        string longBody = string.Concat(Enumerable.Repeat("请逐句分析逻辑结构并结合上下文给出例证。", 20));
        Assert.True(longBody.Length > 300);
        Assert.True(CompanionPromptsHelper.Upsert(prefs, new CompanionPromptItem
        {
            Id = "long1",
            Command = "deep",
            Title = "深度精读",
            Prompt = longBody,
        }));
        var saved = CompanionPromptsHelper.GetItems(prefs).First(x => x.Id == "long1");
        Assert.Equal(longBody, saved.Prompt);
        Assert.Equal("深度精读", saved.DisplayTitle);

        prefs.CompanionSelectionAction = CompanionPromptsHelper.SelectionActionPromptPrefix + "long1";
        var resolved = CompanionPromptsHelper.ResolvedSelectionPrompt(prefs);
        Assert.NotNull(resolved);
        Assert.Equal(longBody, resolved!.Value.Question);
        Assert.Equal("深度精读", resolved.Value.DisplayTitle);

        CompanionPromptsHelper.Remove(prefs, "long1");
        Assert.Equal("", prefs.CompanionSelectionAction);
        Assert.Null(CompanionPromptsHelper.ResolvedSelectionPrompt(prefs));
    }

    [Fact]
    public void CloudVoiceService_BaiduFreeVoicesMp3StrippingAndXmlSanitization()
    {
        Assert.Equal(3, CloudVoiceService.FreeBuiltinVoices.Length);
        Assert.Contains(CloudVoiceService.FreeBuiltinVoices, v => v.Id == "zh_baidu");
        Assert.Contains(CloudVoiceService.FreeBuiltinVoices, v => v.Id == "en_us");
        Assert.Contains(CloudVoiceService.FreeBuiltinVoices, v => v.Id == "en_uk");
        Assert.Equal("zh_baidu", CloudVoiceService.NormalizeFreeVoiceId("zh_baidu", "en-US"));
        Assert.Equal("en_us", CloudVoiceService.NormalizeFreeVoiceId("en_us", "zh-CN"));
        Assert.Equal("en_uk", CloudVoiceService.NormalizeFreeVoiceId("en_uk", "zh-CN"));

        // EscapeXml strips illegal XML 1.0 control chars and escapes quotes/entities
        string dirty = "A\u0000B\u0007C\u001FD & <tag attr=\"1\" s='2'>";
        Assert.Equal("ABCD &amp; &lt;tag attr=&quot;1&quot; s=&apos;2&apos;&gt;", CloudVoiceService.EscapeXml(dirty));

        // CombineMp3Chunks strips leading ID3v2 (10 + 4 bytes) and trailing ID3v1 (128 bytes "TAG...")
        byte[] payload1 = [0x11, 0x22, 0x33, 0x44];
        byte[] id3v2 = [0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0xAA, 0xBB, 0xCC, 0xDD];
        byte[] id3v1 = new byte[128];
        id3v1[0] = (byte)'T'; id3v1[1] = (byte)'A'; id3v1[2] = (byte)'G';
        byte[] chunk1 = [.. id3v2, .. payload1, .. id3v1];
        byte[] chunk2 = [.. id3v2, 0x55, 0x66];
        byte[] combined = CloudVoiceService.CombineMp3Chunks([chunk1, chunk2]);
        Assert.Equal(new byte[] { 0x11, 0x22, 0x33, 0x44, 0x55, 0x66 }, combined);
    }

    [Fact]
    public void CompanionClient_StripsThinkingStreamsPreviewAndParsesRichMarkdownWithCitations()
    {
        // StripThinking removes completed blocks and flags unclosed <think>
        var (visDone, thinkDone) = CompanionClient.StripThinking("<think>step 1\nstep 2</think>\n宝玉很在意黛玉 [1]。");
        Assert.Equal("宝玉很在意黛玉 [1]。", visDone);
        Assert.False(thinkDone);

        var (visOpen, thinkOpen) = CompanionClient.StripThinking("<THINK>still reasoning...");
        Assert.Equal("", visOpen);
        Assert.True(thinkOpen);

        // FormatStreamingPreview hides trailing 接着问 and partial [e1 / [1 tail
        var (s1, t1) = CompanionClient.FormatStreamingPreview("<think>ok</think>这一回主要写庆寿 [1\n接着问：下一步？");
        Assert.Equal("这一回主要写庆寿", s1);
        Assert.False(t1);

        // ParseRichSegments handles headings, bullets, quote bars, CJK-adjacent bold with inline citations, code, italic, strike
        const string md = """
            ### 人物关系
            - **贾母**：「今日可大好了」 [1]，语气亲昵
            > *闲笔*里藏着 `伏笔` 和 ~~误解~~ [2]
            ---
            **重点 [3]**：细节决定成败
            """;
        var segs = CompanionClient.ParseRichSegments(md);
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Heading && s.Text == "人物关系");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Bullet);
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Bold && s.Text == "贾母");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Citation && s.CitationIndex == 1);
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.QuoteBar);
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Italic && s.Text == "闲笔");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Code && s.Text == "伏笔");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Strike && s.Text == "误解");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Citation && s.CitationIndex == 2);
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Bold && s.Text == "重点");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Citation && s.CitationIndex == 3);

        // Streaming mode trims trailing dangling markdown token
        var streamSegs = CompanionClient.ParseRichSegments("正在分析**", streaming: true);
        Assert.Single(streamSegs);
        Assert.Equal("正在分析", streamSegs[0].Text);
    }

    [Fact]
    public void CompanionClient_SseAccumulatorsReassembleOpenAiAndAnthropicToolCalls()
    {
        var openAi = new CompanionClient.CompanionOpenAISSEAccumulator();
        string[] openAiChunks =
        [
            """{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"search_","arguments":"{\"qu"}}]}}]}""",
            """{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"book","arguments":"ery\":\"铜钥匙\"}"}}]}}]}""",
            """{"choices":[{"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":120,"completion_tokens":30,"prompt_tokens_details":{"cached_tokens":20}}}""",
        ];
        foreach (string c in openAiChunks)
        {
            using var doc = JsonDocument.Parse(c);
            openAi.Ingest(doc.RootElement);
        }
        var openAiStep = openAi.FinalizeStep();
        Assert.Single(openAiStep.ToolCalls);
        Assert.Equal("call_1", openAiStep.ToolCalls[0].CallId);
        Assert.Equal("search_book", openAiStep.ToolCalls[0].Name);
        Assert.Equal("""{"query":"铜钥匙"}""", openAiStep.ToolCalls[0].ArgumentsJson);
        Assert.Equal(100, openAiStep.InputTokens);
        Assert.Equal(30, openAiStep.OutputTokens);
        Assert.Equal(20, openAiStep.CachedTokens);

        var anthropic = new CompanionClient.CompanionAnthropicSSEAccumulator();
        string[] anthropicEvents =
        [
            """{"type":"message_start","message":{"usage":{"input_tokens":80,"cache_read_input_tokens":40}}}""",
            """{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"read_passage","input":{}}}""",
            """{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"passageId\":"}}""",
            """{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\"p1\"}"}}""",
            """{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":18}}""",
        ];
        foreach (string e in anthropicEvents)
        {
            using var doc = JsonDocument.Parse(e);
            anthropic.Ingest(doc.RootElement);
        }
        var anthropicStep = anthropic.FinalizeStep();
        Assert.Single(anthropicStep.ToolCalls);
        Assert.Equal("toolu_1", anthropicStep.ToolCalls[0].CallId);
        Assert.Equal("read_passage", anthropicStep.ToolCalls[0].Name);
        Assert.Equal("""{"passageId":"p1"}""", anthropicStep.ToolCalls[0].ArgumentsJson);
        Assert.Equal(80, anthropicStep.InputTokens);
        Assert.Equal(40, anthropicStep.CachedTokens);
        Assert.Equal(18, anthropicStep.OutputTokens);

        // Evidence citation parsing supports both [e1] and legacy [2]
        var segs = CompanionClient.ParseRichSegments("林岚留下铜钥匙 [e1]，后文再次印证 [2]。");
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Citation && s.CitationIndex == 1);
        Assert.Contains(segs, s => s.Kind == CompanionClient.CompanionRichKind.Citation && s.CitationIndex == 2);
        var (preview, _) = CompanionClient.FormatStreamingPreview("这里有一句 [e1");
        Assert.Equal("这里有一句", preview);
    }

    [Fact]
    public async Task CompanionClient_ExecuteTurnEnforcesCanaryGuardRepairAndSingleDowngrade()
    {
        string coreDir = Path.Combine(_tempDir, "core-turn");
        Directory.CreateDirectory(coreDir);
        using var core = YuyueCore.Open(coreDir, "TestWin", "windows");
        var book = core.ImportBook(TestPaths.Fixture("companion", "novel-sample.txt"));
        core.ConfirmReadUpTo(book.Id, new Position(1u, 2u), "zh");

        int round = 0;
        var ans = await CompanionClient.ExecuteTurnAsync(
            core: core,
            makeRequest: cap => new CompanionTurnRequest(
                BookId: book.Id,
                AttemptId: "w1",
                Question: "铜钥匙是谁给的？",
                ActionKind: null,
                Scope: CompanionScope.ReadOnly,
                Capability: cap,
                SelectionSpan: null,
                SelectionText: null,
                Anchor: new Position(1u, 2u),
                StrictTextOnlyInherited: false,
                PriorTurns: [],
                UiLang: "zh",
                GlobalPrompt: null,
                ContextCharBudget: null,
                IsCloudModel: true,
                RetryOfTurnId: null),
            initialCapability: CompanionCapability.ToolCalling,
            here: new Position(1u, 2u),
            providerLabel: "Test · model",
            hasGlobalPrompt: false,
            sendTurn: (msgs, tools, _, _, _) =>
            {
                foreach (var m in msgs)
                {
                    Assert.DoesNotContain("CANARY_CH3_BODY_BETRAYAL", m.Content, StringComparison.Ordinal);
                    Assert.DoesNotContain("CANARY_CH3_TITLE_SPOILER", m.Content, StringComparison.Ordinal);
                }
                round++;
                if (round == 1)
                {
                    Assert.NotEmpty(tools);
                    return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                        "", [new CompanionClient.CompanionToolCall("c1", "search_book", """{"query":"铜钥匙"}""")],
                        "tool_calls", 100, 20, 0, false));
                }
                if (round == 2)
                {
                    var toolMsg = msgs.Last(m => m.Role == "tool");
                    using var td = JsonDocument.Parse(toolMsg.Content);
                    string pid = td.RootElement.GetProperty("hits")[0].GetProperty("passageId").GetString()!;
                    return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                        "", [new CompanionClient.CompanionToolCall("c2", "read_passage", JsonSerializer.Serialize(new { passageId = pid }))],
                        "tool_calls", 120, 20, 0, false));
                }
                if (round == 3)
                {
                    var toolMsg = msgs.Last(m => m.Role == "tool");
                    using var td = JsonDocument.Parse(toolMsg.Content);
                    string eid = td.RootElement.GetProperty("evidenceId").GetString()!;
                    return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                        $"林岚把铜钥匙交给了林舟 [{eid}]，还有虚构编号 [e99]。", [],
                        "stop", 150, 40, 0, false));
                }
                return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                    "林岚把铜钥匙交给了林舟 [e1]。\n接着问：他为何带着钥匙？｜书房里还有什么？", [],
                    "stop", 160, 30, 0, false));
            });

        Assert.Equal(4, round);
        Assert.Contains("[e1]", ans.Text, StringComparison.Ordinal);
        Assert.DoesNotContain("[e99]", ans.Text, StringComparison.Ordinal);
        Assert.Single(ans.Sources);
        Assert.Equal(2, ans.NextQuestions?.Count);

        int downgradeCalls = 0;
        var ans2 = await CompanionClient.ExecuteTurnAsync(
            core: core,
            makeRequest: cap => new CompanionTurnRequest(
                BookId: book.Id,
                AttemptId: "w2",
                Question: "前两章氛围如何？",
                ActionKind: null,
                Scope: CompanionScope.ReadOnly,
                Capability: cap,
                SelectionSpan: null,
                SelectionText: null,
                Anchor: new Position(1u, 2u),
                StrictTextOnlyInherited: false,
                PriorTurns: [],
                UiLang: "zh",
                GlobalPrompt: null,
                ContextCharBudget: null,
                IsCloudModel: true,
                RetryOfTurnId: null),
            initialCapability: CompanionCapability.ToolCalling,
            here: new Position(1u, 2u),
            providerLabel: "Test · model",
            hasGlobalPrompt: false,
            sendTurn: (_, tools, _, _, _) =>
            {
                downgradeCalls++;
                if (downgradeCalls == 1)
                {
                    Assert.NotEmpty(tools);
                    throw new CompanionClient.ToolsUnsupportedException("tools are not supported");
                }
                Assert.Empty(tools);
                return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                    "这是降级为纯文本后的回答。", [], "stop", 50, 20, 0, false));
            });

        Assert.Equal(2, downgradeCalls);
        Assert.Equal("这是降级为纯文本后的回答。", ans2.Text);
    }

    [Fact]
    public void CompanionStudioService_DrivesMultiBookResearchRevocationAndNotes()
    {
        string coreDir = Path.Combine(_tempDir, "core-studio");
        Directory.CreateDirectory(coreDir);
        using var core = YuyueCore.Open(coreDir, "TestWinStudio", "windows");
        var book1 = core.ImportBook(TestPaths.Fixture("companion", "novel-sample.txt"));
        var book2 = core.ImportBook(TestPaths.Fixture("companion", "concept-sample.txt"));
        core.ConfirmReadUpTo(book1.Id, new Position(1u, 2u), "zh");
        core.ConfirmReadUpTo(book2.Id, new Position(0u, 2u), "zh");

        var studio = new CompanionStudioService(core, book1.Id, "zh");
        var plan = studio.BeginResearch(
            [new ResearchBookSpec(book1.Id, CompanionScope.ReadOnly), new ResearchBookSpec(book2.Id, CompanionScope.ReadOnly)],
            "比较两本书");
        var search = studio.SearchResearch(plan.SessionId, "铜钥匙");
        Assert.Equal(2, search.Groups.Length);

        var firstHit = search.Groups.First(g => g.BookId == book1.Id).Hits[0];
        var ev = studio.ReadResearchPassage(plan.SessionId, firstHit.PassageId);
        var saved = studio.SaveResearchNote(
            null,
            "对照笔记",
            "对比结论",
            [new ResearchNoteCitation(ev.BookId, ev.BookTitle, ev.SectionLabel, ev.Span, ev.Text, false)]);
        Assert.Contains("对照笔记", studio.ExportResearchNoteMarkdown(saved.Id));
        Assert.NotEmpty(studio.ListResearchNotes());

        var revokedStatuses = studio.RevokeResearchBook(plan.SessionId, book1.Id);
        Assert.True(revokedStatuses.First(s => s.BookId == book1.Id).Revoked);
    }

    [Fact]
    public void CompanionDeckGeometry_ClampsSidebarFloating8WayResizeAndDockThresholds()
    {
        Assert.Equal(CompanionDisplayMode.Sidebar, CompanionDeckGeometry.ParseMode(null));
        Assert.Equal(CompanionDisplayMode.Sidebar, CompanionDeckGeometry.ParseMode("sidebar"));
        Assert.Equal(CompanionDisplayMode.Floating, CompanionDeckGeometry.ParseMode("FLOATING"));
        Assert.Equal("floating", CompanionDeckGeometry.ModeKey(CompanionDisplayMode.Floating));
        Assert.Equal("sidebar", CompanionDeckGeometry.ModeKey(CompanionDisplayMode.Sidebar));

        Assert.Equal(CompanionDeckGeometry.MinSidebarWidth, CompanionDeckGeometry.ClampSidebarWidth(120, 1200)); // 320 min
        Assert.Equal(640, CompanionDeckGeometry.ClampSidebarWidth(900, 1000)); // stageWidth - 360 (macOS parity)
        Assert.Equal(CompanionDeckGeometry.MaxSidebarWidth, CompanionDeckGeometry.ClampSidebarWidth(900, 1200)); // 680 cap
        Assert.Equal(CompanionDeckGeometry.MinSidebarWidth, CompanionDeckGeometry.ClampSidebarWidth(500, 600)); // narrow floor

        var defRect = CompanionDeckGeometry.DefaultFloatingRect(1280, 800);
        Assert.InRange(defRect.Width, CompanionDeckGeometry.MinWidth, CompanionDeckGeometry.MaxFloatingWidthForStage(1280));
        Assert.InRange(defRect.Height, CompanionDeckGeometry.MinHeight, 800 - CompanionDeckGeometry.EdgeMargin * 2);
        Assert.True(defRect.X >= CompanionDeckGeometry.EdgeMargin);
        Assert.True(defRect.Right <= 1280 - CompanionDeckGeometry.EdgeMargin);

        // Floating width has no artificial 620px cap — expands up to container width minus margins (macOS parity)
        var wideFloat = CompanionDeckGeometry.ClampFloatingRect(new CompanionRect(10, 20, 2000, 600), 1280, 800);
        Assert.Equal(1280 - CompanionDeckGeometry.EdgeMargin * 2, wideFloat.Width);

        var start = new CompanionRect(400, 100, 400, 500);

        // West resize keeps right edge anchored and can grow past 620px all the way to left margin
        var west = CompanionDeckGeometry.ApplyResize(start, CompanionResizeEdge.West, -60, 0, 1280, 800);
        Assert.Equal(start.Right, west.Right);
        Assert.Equal(460, west.Width);
        var westWide = CompanionDeckGeometry.ApplyResize(start, CompanionResizeEdge.West, -500, 0, 1280, 800);
        Assert.Equal(CompanionDeckGeometry.EdgeMargin, westWide.X);
        Assert.Equal(start.Right - CompanionDeckGeometry.EdgeMargin, westWide.Width);

        // East resize keeps left edge anchored and can grow past 620px all the way to right margin
        var east = CompanionDeckGeometry.ApplyResize(start, CompanionResizeEdge.East, 50, 0, 1280, 800);
        Assert.Equal(start.X, east.X);
        Assert.Equal(450, east.Width);
        var eastWide = CompanionDeckGeometry.ApplyResize(start, CompanionResizeEdge.East, 600, 0, 1280, 800);
        Assert.Equal(1280 - CompanionDeckGeometry.EdgeMargin, eastWide.Right);
        Assert.Equal(1280 - CompanionDeckGeometry.EdgeMargin - start.X, eastWide.Width);

        // NorthWest resize keeps bottom-right anchored
        var nw = CompanionDeckGeometry.ApplyResize(start, CompanionResizeEdge.NorthWest, 40, 30, 1280, 800);
        Assert.Equal(start.Right, nw.Right);
        Assert.Equal(start.Bottom, nw.Bottom);
        Assert.Equal(360, nw.Width);
        Assert.Equal(470, nw.Height);

        // SouthEast resize clamps to min dimensions (340 x 400) when dragged far negative
        var seMin = CompanionDeckGeometry.ApplyResize(start, CompanionResizeEdge.SouthEast, -500, -500, 1280, 800);
        Assert.Equal(start.X, seMin.X);
        Assert.Equal(start.Y, seMin.Y);
        Assert.Equal(CompanionDeckGeometry.MinWidth, seMin.Width);
        Assert.Equal(CompanionDeckGeometry.MinHeight, seMin.Height);

        // Right-edge magnetic dock & sidebar undock thresholds
        Assert.False(CompanionDeckGeometry.ShouldArmRightEdgeDock(1100, 1280));
        Assert.True(CompanionDeckGeometry.ShouldArmRightEdgeDock(1250, 1280));
        Assert.False(CompanionDeckGeometry.ShouldUndockOnDrag(3, 3));
        Assert.True(CompanionDeckGeometry.ShouldUndockOnDrag(6, 0));

        // Detached OS screen-space placement: places outside reader window when screen permits
        var primaryWork = new CompanionDeckGeometry.ScreenRectInt(0, 0, 1920, 1040);
        var secondaryWork = new CompanionDeckGeometry.ScreenRectInt(1920, 0, 1920, 1040);
        var ownerWin = new CompanionDeckGeometry.ScreenRectInt(180, 120, 1100, 760);

        var outsideRight = CompanionDeckGeometry.ResolveFloatingScreenBounds(
            404, 600, null, null, 1.0, ownerWin, [primaryWork, secondaryWork]);
        Assert.Equal(ownerWin.Right + (int)CompanionDeckGeometry.ExteriorGapDip, outsideRight.X);
        Assert.Equal(404, outsideRight.Width);

        // Places outside to the left when reader sits near right edge of single display
        var rightOwner = new CompanionDeckGeometry.ScreenRectInt(760, 120, 1100, 760);
        var outsideLeft = CompanionDeckGeometry.ResolveFloatingScreenBounds(
            404, 600, null, null, 1.0, rightOwner, [primaryWork]);
        Assert.Equal(rightOwner.X - (int)CompanionDeckGeometry.ExteriorGapDip, outsideLeft.Right);

        // Preserves saved position on secondary display, and recovers if secondary display is unplugged
        var onSecondary = CompanionDeckGeometry.ResolveFloatingScreenBounds(
            420, 640, 2300, 180, 1.0, ownerWin, [primaryWork, secondaryWork]);
        Assert.Equal(2300, onSecondary.X);
        Assert.Equal(180, onSecondary.Y);

        var recoveredPrimary = CompanionDeckGeometry.ResolveFloatingScreenBounds(
            420, 640, 2300, 180, 1.0, ownerWin, [primaryWork]);
        Assert.True(recoveredPrimary.Right <= primaryWork.Right - (int)CompanionDeckGeometry.ScreenEdgeMarginDip);
        Assert.True(recoveredPrimary.X >= primaryWork.X + (int)CompanionDeckGeometry.ScreenEdgeMarginDip);

        // Moving outside reader window to the right (> stageWidth + 8) disarms dock so exterior placement never snaps back
        Assert.True(CompanionDeckGeometry.ShouldArmRightEdgeDockInStage(1260, 400, 1280, 800));
        Assert.False(CompanionDeckGeometry.ShouldArmRightEdgeDockInStage(1310, 400, 1280, 800));
        Assert.False(CompanionDeckGeometry.ShouldArmRightEdgeDockInStage(1260, -30, 1280, 800));
    }

    [Fact]
    public void CompanionStudioService_CoverageSummariesEqual_ComparesArrayFieldsByValue()
    {
        static ReadCoverageSummary MakeSummary(uint coveredSections = 2, uint endSentence = 8, bool whole = false) =>
            new(
                Revision: new TextRevision("book-1", 1, "abc123"),
                Generation: "gen-1",
                HasReadableText: true,
                WholeBookPref: whole,
                ScopeLabel: "仅限已读",
                Sections:
                [
                    new ReadSectionCoverage(
                        Section: 0,
                        Label: "第一章",
                        Spans: [new TextSpan(0, new TextPoint(0, 0), new TextPoint(endSentence, 0))],
                        Full: true,
                        CharCount: 1200),
                ],
                TotalSections: 10,
                CoveredSections: coveredSections,
                NeedsLegacyConfirm: false,
                LegacyBreakpoint: null,
                LegacyFraction: null,
                HasConflict: false,
                ConflictBranches:
                [
                    new CoverageBranchSummary("gen-1", "dev-a", "Win", "仅限已读", coveredSections, 1200, 1700000000),
                ]);

        var first = MakeSummary();
        var second = MakeSummary();

        // Default C# record equality returns false because Sections & ConflictBranches are distinct arrays
        Assert.NotEqual(first, second);
        Assert.True(CompanionStudioService.CoverageSummariesEqual(first, second));
        Assert.True(CompanionStudioService.CoverageSummariesEqual(null, null));
        Assert.False(CompanionStudioService.CoverageSummariesEqual(first, null));
        Assert.False(CompanionStudioService.CoverageSummariesEqual(first, MakeSummary(coveredSections: 3)));
        Assert.False(CompanionStudioService.CoverageSummariesEqual(first, MakeSummary(endSentence: 9)));
        Assert.False(CompanionStudioService.CoverageSummariesEqual(first, MakeSummary(whole: true)));
    }

    [Fact]
    public void CompanionMention_FindsRemovesAndFiltersShelfBooks()
    {
        var mStart = CompanionMention.FindActiveMatch("@红楼", 3);
        Assert.NotNull(mStart);
        Assert.Equal(0, mStart!.Value.TokenStart);
        Assert.Equal(3, mStart.Value.TokenLength);
        Assert.Equal("红楼", mStart.Value.Query);

        // After CJK comma with fullwidth ＠
        string cjkInput = "对比一下，＠三体";
        var mCjk = CompanionMention.FindActiveMatch(cjkInput, cjkInput.Length);
        Assert.NotNull(mCjk);
        Assert.Equal("三体", mCjk!.Value.Query);

        // Email address must NOT trigger a mention
        Assert.Null(CompanionMention.FindActiveMatch("user@example.com", 10));

        // Space after @token cancels active match
        Assert.Null(CompanionMention.FindActiveMatch("对比 @红楼 人物", "对比 @红楼 人物".Length));

        // RemoveMatch collapses double spaces cleanly
        string withToken = "对比 @novel 的结构";
        var mMid = CompanionMention.FindActiveMatch(withToken, 9);
        Assert.NotNull(mMid);
        var (cleaned, caret) = CompanionMention.RemoveMatch(withToken, mMid!.Value);
        Assert.Equal("对比 的结构", cleaned);
        Assert.Equal(3, caret);

        // FilterBooks prioritizes current book first and filters by title
        string coreDir = Path.Combine(_tempDir, "core-mention");
        Directory.CreateDirectory(coreDir);
        using var core = YuyueCore.Open(coreDir, "TestWinMention", "windows");
        var b1 = core.ImportBook(TestPaths.Fixture("companion", "novel-sample.txt"));
        var b2 = core.ImportBook(TestPaths.Fixture("companion", "concept-sample.txt"));
        var shelf = core.Books();

        var ordered = CompanionMention.FilterBooks(shelf, b1.Id, "");
        Assert.True(ordered.Count >= 2);
        Assert.Equal(b1.Id, ordered[0].Id);

        var narrowed = CompanionMention.FilterBooks(shelf, b1.Id, b2.Title);
        Assert.Single(narrowed);
        Assert.Equal(b2.Id, narrowed[0].Id);
    }

    [Fact]
    public async Task CompanionClient_ExecuteMultiBookTurnSearchesRewritesCitationsAndDowngrades()
    {
        string coreDir = Path.Combine(_tempDir, "core-multibook");
        Directory.CreateDirectory(coreDir);
        using var core = YuyueCore.Open(coreDir, "TestWinMulti", "windows");
        var book1 = core.ImportBook(TestPaths.Fixture("companion", "novel-sample.txt"));
        var book2 = core.ImportBook(TestPaths.Fixture("companion", "concept-sample.txt"));
        core.ConfirmReadUpTo(book1.Id, new Position(1u, 2u), "zh");
        core.ConfirmReadUpTo(book2.Id, new Position(0u, 2u), "zh");

        var refs = new[]
        {
            new CompanionClient.CompanionReferencedBook(book1.Id, book1.Title),
            new CompanionClient.CompanionReferencedBook(book2.Id, book2.Title),
        };

        int round = 0;
        var ans = await CompanionClient.ExecuteMultiBookTurnAsync(
            core: core,
            currentBookId: book1.Id,
            referencedBooks: refs,
            question: "比较两本书里的关键线索",
            quote: null,
            effectiveScope: CompanionClient.CompanionUserScope.Read,
            initialCapability: CompanionCapability.ToolCalling,
            here: new Position(1u, 2u),
            uiLang: "zh",
            globalPrompt: null,
            providerLabel: "Test · model",
            sendTurn: (msgs, tools, _, _, _) =>
            {
                round++;
                if (round == 1)
                {
                    Assert.Equal(2, tools.Count);
                    return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                        "",
                        [new CompanionClient.CompanionToolCall("mc1", "search_books", """{"query":"铜钥匙"}""")],
                        "tool_calls", 100, 20, 0, false));
                }
                if (round == 2)
                {
                    var toolMsg = msgs.Last(m => m.Role == "tool");
                    using var td = JsonDocument.Parse(toolMsg.Content);
                    string? pid1 = null;
                    foreach (var grp in td.RootElement.GetProperty("groups").EnumerateArray())
                    {
                        var hits = grp.GetProperty("hits");
                        if (hits.GetArrayLength() > 0 && pid1 is null)
                            pid1 = hits[0].GetProperty("passageId").GetString();
                    }
                    Assert.False(string.IsNullOrEmpty(pid1));
                    return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                        "",
                        [new CompanionClient.CompanionToolCall("mc2", "read_passage", JsonSerializer.Serialize(new { passageId = pid1 }))],
                        "tool_calls", 110, 20, 0, false));
                }
                var readMsg = msgs.Last(m => m.Role == "tool");
                using var rd = JsonDocument.Parse(readMsg.Content);
                string eid = rd.RootElement.GetProperty("evidenceId").GetString()!;
                return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                    $"两本书的线索呼应如下 [{eid}]。", [], "stop", 140, 35, 0, false));
            });

        Assert.Equal(3, round);
        Assert.Contains("[1]", ans.Text, StringComparison.Ordinal);
        Assert.Single(ans.Sources);
        Assert.Equal(book1.Id, ans.Sources[0].BookId);
        Assert.NotNull(ans.Context);
        Assert.Equal(2, ans.Context!.ToolCallsUsed);

        // PlainText downgrade path when tools are unsupported
        int dgCalls = 0;
        var ansFallback = await CompanionClient.ExecuteMultiBookTurnAsync(
            core: core,
            currentBookId: book1.Id,
            referencedBooks: refs,
            question: "铜钥匙",
            quote: null,
            effectiveScope: CompanionClient.CompanionUserScope.Read,
            initialCapability: CompanionCapability.ToolCalling,
            here: new Position(1u, 2u),
            uiLang: "zh",
            globalPrompt: null,
            providerLabel: "Test · model",
            sendTurn: (_, tools, _, _, _) =>
            {
                dgCalls++;
                if (dgCalls == 1)
                {
                    Assert.NotEmpty(tools);
                    throw new CompanionClient.ToolsUnsupportedException("no tools");
                }
                Assert.Empty(tools);
                return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                    "降级纯文本多书对照结论。", [], "stop", 60, 20, 0, false));
            });

        Assert.Equal(2, dgCalls);
        Assert.Equal("降级纯文本多书对照结论。", ansFallback.Text);
    }

    [Fact]
    public void AlignedPlaybackCoverage_SeekingIntoAlignedSentenceDoesNotConfirmIt()
    {
        static SyncRow Row(uint sentence, uint start, uint end, SyncBy by = SyncBy.Auto) =>
            new(0u, sentence, start, end, by, 255, false);

        var playback = new AlignedPlaybackCoverage([
            Row(0u, 0u, 800u),
            Row(1u, 2000u, 2500u),
            Row(2u, 2500u, 2600u),
            Row(3u, 2600u, 2700u, SyncBy.Spread),
        ]);

        Assert.Empty(playback.Completed(0.0, 0.2));
        playback.Reset();
        // Seeking into sentence 1 (at 2.2s) and crossing into sentence 2 only confirms sentence 2 (not 1 or Spread 3).
        Assert.Equal([2u], playback.Completed(2.2, 2.8).Select(r => r.Sentence).ToArray());
        Assert.Empty(playback.Completed(2.8, 3.0));

        // Large forward jump resets continuity without confirming skipped sentences.
        playback.Reset();
        Assert.Empty(playback.Completed(0.0, 2.7, maxStepSeconds: 1.5));

        // Playing continuously across both boundaries confirms sentence 0.
        playback.Reset();
        Assert.Equal([0u], playback.Completed(0.0, 0.8).Select(r => r.Sentence).ToArray());
    }

    [Fact]
    public void TypedModelErrorsAndStreamingPreview_AvoidSubstringFalsePositives()
    {
        Assert.True(CompanionClient.IsFatalModelError(new BudgetExceededException("cap reached", isTts: false)));
        Assert.True(CompanionClient.IsFatalModelError(new CompanionClient.HttpStatusException(401, "invalid key", CompanionClient.CompanionErrorKind.BadKey)));
        Assert.True(CompanionClient.IsFatalModelError(new CompanionClient.HttpStatusException(402, "insufficient credit", CompanionClient.CompanionErrorKind.NoCredit)));
        Assert.False(CompanionClient.IsFatalModelError(new CompanionClient.HttpStatusException(429, "rate limited", CompanionClient.CompanionErrorKind.RateLimited)));
        Assert.False(CompanionClient.IsFatalModelError(new InvalidOperationException("余额不足（非类型化普通异常不猜文案）")));

        Assert.Equal("他在文中接着问了一句为什么。\n第二段依然保留。", CompanionClient.FormatStreamingPreview("他在文中接着问了一句为什么。\n第二段依然保留。\n接着问：后续如何？").Visible);
        Assert.Equal("正文内容。", CompanionClient.FormatStreamingPreview("正文内容。\nFollow-up: What happened next?").Visible);
        Assert.Equal("Step 1.\nNext: he leaves the city.", CompanionClient.FormatStreamingPreview("Step 1.\nNext: he leaves the city.").Visible);
    }

    [Fact]
    public async Task BookCompanionSearchNotesTool_RespectsSpoilerFenceAndSurfacesNoteText()
    {
        string coreDir = Path.Combine(_tempDir, "companion-notes-core");
        using var core = YuyueCore.Open(coreDir, "TestWin", "windows");
        var book = core.ImportBook(TestPaths.Fixture("companion", "novel-sample.txt"));
        core.ConfirmReadUpTo(book.Id, new Position(1u, 2u), "zh");

        var s0 = core.Sentences(book.Id, 0u);
        var mark = core.AddMark(
            book.Id,
            0u,
            new TextPoint(1u, 0u),
            new TextPoint(1u, (uint)s0[1].Length),
            s0[1],
            MarkStyle.Yellow,
            "这把铜钥匙一定是后续剧情的关键伏笔。");
        var s2 = core.Sentences(book.Id, 2u);
        core.AddMark(
            book.Id,
            2u,
            new TextPoint(1u, 0u),
            new TextPoint(1u, (uint)s2[1].Length),
            s2[1],
            MarkStyle.Pink,
            "CANARY_UNREAD_WIN_THOUGHT");

        int round = 0;
        bool sawSearchNotes = false;
        var ans = await CompanionClient.ExecuteTurnAsync(
            core: core,
            makeRequest: cap => new CompanionTurnRequest(
                BookId: book.Id,
                AttemptId: "win-notes-1",
                Question: "我之前关于伏笔写过什么想法？",
                ActionKind: "notes",
                Scope: CompanionScope.ReadOnly,
                Capability: cap,
                SelectionSpan: null,
                SelectionText: null,
                Anchor: new Position(1u, 2u),
                StrictTextOnlyInherited: false,
                PriorTurns: [],
                UiLang: "zh",
                GlobalPrompt: null,
                ContextCharBudget: null,
                IsCloudModel: true,
                RetryOfTurnId: null,
                AnchorMarkId: null,
                IncludeNotes: true),
            initialCapability: CompanionCapability.ToolCalling,
            here: new Position(1u, 2u),
            providerLabel: "Test · model",
            hasGlobalPrompt: false,
            sendTurn: (msgs, tools, _, _, _) =>
            {
                foreach (var m in msgs)
                    Assert.DoesNotContain("CANARY_UNREAD_WIN_THOUGHT", m.Content, StringComparison.Ordinal);
                round++;
                if (round == 1)
                {
                    sawSearchNotes = tools.Any(t => t.Name == "search_notes");
                    return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                        "", [new CompanionClient.CompanionToolCall("sn1", "search_notes", """{"query":"伏笔"}""")],
                        "tool_calls", 100, 20, 0, false));
                }
                var toolMsg = msgs.Last(m => m.Role == "tool");
                using var td = JsonDocument.Parse(toolMsg.Content);
                string eid = td.RootElement.GetProperty("notes")[0].GetProperty("evidenceId").GetString()!;
                return Task.FromResult(new CompanionClient.CompanionTurnStepResult(
                    $"你在前文记过关于关键伏笔的想法 [{eid}]。", [],
                    "stop", 140, 30, 0, false));
            });

        Assert.True(sawSearchNotes);
        Assert.Single(ans.Sources);
        Assert.Equal(mark.Id, ans.Sources[0].MarkId);
        Assert.Contains("关键伏笔", ans.Sources[0].NoteText ?? "", StringComparison.Ordinal);
        Assert.Equal(1, ans.Context?.NoteCount);
    }
}
