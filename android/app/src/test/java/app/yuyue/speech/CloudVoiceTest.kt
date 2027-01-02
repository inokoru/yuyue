package app.yuyue.speech

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger

class CloudVoiceTest {

    @Test
    fun providerCatalogGroupsAndPaidFlagsMatchCurrentProviders() {
        val gridTiles = CloudVoice.Provider.entries.filter { it != CloudVoice.Provider.Local }
        assertEquals(18, gridTiles.size)
        assertEquals(7, gridTiles.count { it.group == CloudVoice.Group.Domestic })
        assertEquals(7, gridTiles.count { it.group == CloudVoice.Group.Global })
        assertEquals(4, gridTiles.count { it.group == CloudVoice.Group.Local })
        assertTrue(CloudVoice.Provider.Moss.isPaidCloud)
        assertTrue(CloudVoice.Provider.Gemini.isPaidCloud)
        assertTrue(CloudVoice.Provider.Local.isLocal)
        assertTrue(!CloudVoice.Provider.Local.isPaidCloud)
        assertTrue(CloudVoice.Provider.Edge.isFreeOnline)
        assertTrue(!CloudVoice.Provider.Edge.isPaidCloud)
        assertTrue(CloudVoice.Provider.Free.isFreeOnline)
        assertTrue(!CloudVoice.Provider.Free.isPaidCloud)
        assertTrue(CloudVoice.Provider.Xiaomi.isPaidCloud)
    }

    @Test
    fun speechEndpointNormalizesHostAndPreservesExplicitPaths() {
        assertNull(CloudVoice.speechEndpoint("   "))
        assertEquals(
            "http://127.0.0.1:3900/v1/audio/speech",
            CloudVoice.speechEndpoint("http://127.0.0.1:3900"),
        )
        assertEquals(
            "http://192.168.1.5:17493/v1/audio/speech",
            CloudVoice.speechEndpoint(" http://192.168.1.5:17493/v1/ "),
        )
        assertEquals(
            "http://192.168.1.5:8000/v1/audio/speech",
            CloudVoice.speechEndpoint("http://192.168.1.5:8000/v1/audio/speech/"),
        )
        assertEquals(
            "http://192.168.1.5:9000/custom/audio/speech",
            CloudVoice.speechEndpoint("http://192.168.1.5:9000/custom/audio/speech"),
        )
        assertEquals(
            "http://192.168.1.5:8000/v1",
            CloudVoice.normalizedBaseV1("http://192.168.1.5:8000/v1/audio/speech"),
        )
    }

    @Test
    fun sniffExtDetectsAudioHeadersAccurately() {
        assertEquals("wav", CloudVoice.sniffExt("RIFF\u0000\u0000".toByteArray(), "mp3"))
        assertEquals("mp3", CloudVoice.sniffExt("ID3\u0004\u0000".toByteArray(), "wav"))
        assertEquals(
            "mp3",
            CloudVoice.sniffExt(byteArrayOf(0xFF.toByte(), 0xFB.toByte(), 0x90.toByte(), 0x64.toByte()), "wav"),
        )
        assertEquals("flac", CloudVoice.sniffExt("fLaC\u0000".toByteArray(), "wav"))
        assertEquals("ogg", CloudVoice.sniffExt("OggS\u0000".toByteArray(), "wav"))
        assertEquals("mp3", CloudVoice.sniffExt(byteArrayOf(0x01, 0x02), "mp3"))
    }

    @Test
    fun builtinProviderVoiceTablesHaveExpectedCoverage() {
        assertEquals(8, CloudVoice.xiaomiVoices.size)
        assertTrue(CloudVoice.xiaomiVoices.any { it.id == "冰糖" && it.lang == "zh-CN" })
        assertTrue(CloudVoice.xiaomiVoices.any { it.id == "Mia" && it.lang == "en-US" })
        assertTrue(CloudVoice.siliconFlowPresets.isNotEmpty())
        assertTrue(CloudVoice.dashScopeVoices.isNotEmpty())
        assertTrue(CloudVoice.miniMaxPresets.isNotEmpty())
        assertTrue(CloudVoice.deepgramVoices.all { it.lang == "en-US" })
    }

    @Test
    fun freeOnlineVoicesRouteAllLanguagesToSentenceCapableEndpoints() {
        assertEquals(listOf("zh_baidu", "en_us", "en_uk"), CloudVoice.freeOnlineVoices.map { it.id })
        assertEquals("baidu_zh", CloudVoice.freeOnlineRoute("zh_baidu", "你好，世界。", "zh-CN"))
        assertEquals("baidu_en", CloudVoice.freeOnlineRoute("en_us", "Hello world.", "en-US"))
        assertEquals("baidu_uk", CloudVoice.freeOnlineRoute("en_uk", "Hello world.", "en-GB"))
        // Chosen speaker stays locked even when a sentence mixes CJK and English.
        assertEquals("baidu_en", CloudVoice.freeOnlineRoute("en_us", "Hello，孔子说。", "en-US"))
        assertEquals("baidu_uk", CloudVoice.freeOnlineRoute("en_uk", "Chapter 1 · 序章", "en-GB"))
        assertEquals("baidu_zh", CloudVoice.freeOnlineRoute("zh_baidu", "Chapter 3", "en-US"))

        for (route in listOf("baidu_zh", "baidu_en", "baidu_uk")) {
            val url = CloudVoice.freeOnlineUrl(route, "hello")
            assertTrue(url.startsWith("https://fanyi.baidu.com/gettts?"))
            assertTrue(!url.contains("dict.youdao.com"))
        }
    }

    @Test
    fun edgeTtsGeneratesValidSecMsGecV2TokensAndFormatsVoiceNames() {
        assertEquals(
            "2CD23A2CA0B2595A-F3C846C370E05F9CC83ACC5F995C5F5D87A4D0F14CE8936A0F902E64099E38A2",
            EdgeTTS.generateSecMsGecV2(1700000000.0),
        )
        assertEquals(
            "6D50DDDB91812C33-DD68EFB01898B0750C9797D51A5FF93471DFDAE6888A1039D532CBDCCE54545D",
            EdgeTTS.generateSecMsGecV2(1760000000.0),
        )
        assertEquals(
            "Microsoft Server Speech Text to Speech Voice (zh-CN, XiaoxiaoNeural)",
            EdgeTTS.formatVoiceName("zh-CN-XiaoxiaoNeural"),
        )
        assertEquals(
            "Microsoft Server Speech Text to Speech Voice (zh-CN-liaoning, XiaobeiNeural)",
            EdgeTTS.formatVoiceName("zh-CN-liaoning-XiaobeiNeural"),
        )
        assertEquals(38, CloudVoice.edgeVoices.size)
        for (locale in listOf("fr-FR", "fr-CA", "de-DE", "es-ES", "ko-KR", "it-IT", "pt-BR", "ru-RU")) {
            assertEquals("Expected 2 curated voices for $locale", 2, CloudVoice.edgeVoices.count { it.lang == locale })
        }
        assertTrue(CloudVoice.edgeVoices.any { it.id == "zh-CN-XiaoxiaoNeural" && it.lang == "zh-CN" })
        assertTrue(CloudVoice.edgeVoices.any { it.id == "en-US-AvaMultilingualNeural" && it.lang == "en-US" })
    }

    @Test
    fun localAdvancedParamsBuildRequestSafelyAndInvalidateCacheKey() {
        assertTrue(CloudVoice.parseOptionalJsonObject("").isSuccess)
        assertTrue(CloudVoice.parseOptionalJsonObject("""{"speed":1.1}""").isSuccess)
        assertTrue(CloudVoice.parseOptionalJsonObject("[1,2]").isFailure)
        assertTrue(CloudVoice.parseOptionalJsonObject("{broken").isFailure)

        val p1 = CloudVoice.LocalTtsAdvancedParams(
            responseFormat = "mp3",
            languageMode = "auto",
            instructions = "calm narrator",
            extraBody = """{"input":"HACKED","speed":1.15,"seed":42}""",
            customHeaders = """{"X-Api-Version":"2","X-Trace":"abc"}""",
        )
        val built = CloudVoice.buildLocalSpeechRequest(
            model = "kokoro",
            voiceID = "af_heart",
            text = "Hello world",
            language = "en-US",
            actingInstruction = null,
            apiKey = "secret-key",
            params = p1,
        )
        assertEquals("mp3", built.expectedExt)
        assertEquals("Hello world", built.bodyMap["input"])
        assertEquals("mp3", built.bodyMap["response_format"])
        assertEquals("en-US", built.bodyMap["language"])
        assertEquals("calm narrator", built.bodyMap["instructions"])
        assertEquals(1.15, (built.bodyMap["speed"] as Number).toDouble(), 1e-6)
        assertEquals(42L, (built.bodyMap["seed"] as Number).toLong())
        assertTrue(built.bodyJson.contains("\"input\":\"Hello world\""))
        assertTrue(built.headers.contains("Authorization" to "Bearer secret-key"))
        assertTrue(built.headers.contains("X-Api-Version" to "2"))
        assertTrue(built.headers.contains("X-Trace" to "abc"))

        val p2 = p1.copy(extraBody = """{"speed":1.25}""")
        assertTrue(p1.cacheFingerprint("kokoro", "en-US") != p2.cacheFingerprint("kokoro", "en-US"))
        assertTrue(p1.cacheFingerprint("kokoro", "en-US") != p1.cacheFingerprint("kokoro", "ja-JP"))

        val refreshHeaders = CloudVoice.localHeaders("local-key", """{"X-Auth":"token-123","X-Org":"book"}""")
        assertTrue(refreshHeaders.contains("Authorization" to "Bearer local-key"))
        assertTrue(refreshHeaders.contains("X-Auth" to "token-123"))
        assertTrue(refreshHeaders.contains("X-Org" to "book"))
    }

    @Test
    fun tier2CloudProvidersSupportModelOverrideMergedInstructionsProtectedExtraBodyAndCacheInvalidation() {
        val tier2 = setOf(
            CloudVoice.Provider.OpenAI,
            CloudVoice.Provider.MiniMax,
            CloudVoice.Provider.DashScope,
            CloudVoice.Provider.Volcengine,
            CloudVoice.Provider.SiliconFlow,
            CloudVoice.Provider.ElevenLabs,
            CloudVoice.Provider.Gemini,
            CloudVoice.Provider.Moss,
            CloudVoice.Provider.Xiaomi,
        )
        for (p in CloudVoice.Provider.entries) {
            assertEquals(p in tier2, p.supportsCloudCustomAndAdvanced)
        }

        val defaultParams = CloudVoice.LocalTtsAdvancedParams()
        assertTrue(defaultParams.isDefault)
        val params = CloudVoice.LocalTtsAdvancedParams(
            modelOverride = "custom-tts-v2",
            instructions = "warm audiobook narrator",
            extraBody = """{"input":"HACK","voice":"HACK","text":"HACK","stream":true,"output_format":"raw","contents":"HACK","messages":"HACK","audio":"HACK","app":"HACK","user":"HACK","speed":1.15,"temperature":0.7}""",
        )
        assertFalse(params.isDefault)
        assertTrue(defaultParams.cacheSignature() != params.cacheSignature())
        assertTrue(params.cacheSignature() != params.copy(modelOverride = "custom-tts-v3").cacheSignature())

        val acting = CloudVoice.Acting(
            instruction = "whisper gently",
            head = "[soft] ",
            tail = "",
            style = null,
            degree = 1.0,
            emotion = "calm",
            prevContext = "prev line",
        )

        // OpenAI
        val openai = CloudVoice.buildCloudSpeechRequest(CloudVoice.Provider.OpenAI, "gpt-4o-mini-tts", "alloy", "Hello", acting, params)
        assertEquals("custom-tts-v2", openai.bodyMap["model"])
        assertEquals("Hello", openai.bodyMap["input"])
        assertEquals("alloy", openai.bodyMap["voice"])
        assertEquals("warm audiobook narrator; whisper gently", openai.bodyMap["instructions"])
        assertEquals(1.15, (openai.bodyMap["speed"] as Number).toDouble(), 1e-6)

        // Moss
        val moss = CloudVoice.buildCloudSpeechRequest(CloudVoice.Provider.Moss, "moss-tts-2.0-pro", "v1", "Hi", acting, params)
        assertEquals("custom-tts-v2", moss.bodyMap["model"])
        assertEquals("Hi", moss.bodyMap["input"])
        assertEquals("v1", moss.bodyMap["voice"])
        assertEquals("warm audiobook narrator; whisper gently", moss.bodyMap["instructions"])
        assertEquals(0.7, (moss.bodyMap["temperature"] as Number).toDouble(), 1e-6)

        // SiliconFlow
        val sf = CloudVoice.buildCloudSpeechRequest(CloudVoice.Provider.SiliconFlow, "FunAudioLLM/CosyVoice2-0.5B", "alex", "Test", acting, params)
        assertEquals("custom-tts-v2", sf.bodyMap["model"])
        assertEquals("Test", sf.bodyMap["input"])
        assertEquals("alex", sf.bodyMap["voice"])
        assertEquals(1.15, (sf.bodyMap["speed"] as Number).toDouble(), 1e-6)

        // DashScope
        val ds = CloudVoice.buildCloudSpeechRequest(CloudVoice.Provider.DashScope, "qwen3-tts-flash", "Cherry", "你好", acting, params)
        assertEquals("custom-tts-v2", ds.bodyMap["model"])
        @Suppress("UNCHECKED_CAST")
        val dsInput = ds.bodyMap["input"] as Map<String, Any?>
        assertEquals("你好", dsInput["text"])
        assertEquals("Cherry", dsInput["voice"])
        assertEquals("warm audiobook narrator; whisper gently", dsInput["instructions"])
        assertEquals(1.15, (ds.bodyMap["speed"] as Number).toDouble(), 1e-6)

        // MiniMax
        val mm = CloudVoice.buildCloudSpeechRequest(CloudVoice.Provider.MiniMax, "speech-2.8-hd", "female-tianmei", "你好", acting, params)
        assertEquals("custom-tts-v2", mm.bodyMap["model"])
        assertEquals("你好", mm.bodyMap["text"])
        assertEquals(false, mm.bodyMap["stream"])
        assertEquals("hex", mm.bodyMap["output_format"])
        assertEquals(0.7, (mm.bodyMap["temperature"] as Number).toDouble(), 1e-6)

        // ElevenLabs
        val el = CloudVoice.buildCloudSpeechRequest(CloudVoice.Provider.ElevenLabs, "eleven_v3", "voice-1", "Line", acting, params)
        assertEquals("custom-tts-v2", el.bodyMap["model_id"])
        assertEquals("[soft] Line", el.bodyMap["text"])
        assertEquals(1.15, (el.bodyMap["speed"] as Number).toDouble(), 1e-6)

        // Gemini
        val gm = CloudVoice.buildCloudSpeechRequest(CloudVoice.Provider.Gemini, "gemini-3.8-flash-tts", "Kore", "Speak", acting, params)
        assertEquals("custom-tts-v2", gm.model)
        assertTrue(gm.bodyMap["contents"] is List<*>)
        assertTrue(gm.bodyJson.contains("warm audiobook narrator; whisper gently"))
        assertEquals(0.7, (gm.bodyMap["temperature"] as Number).toDouble(), 1e-6)

        // Xiaomi
        val xm = CloudVoice.buildCloudSpeechRequest(CloudVoice.Provider.Xiaomi, "mimo-v2.5-tts", "mimo_default", "句子", acting, params)
        assertEquals("custom-tts-v2", xm.bodyMap["model"])
        assertTrue(xm.bodyMap["messages"] is List<*>)
        assertTrue(xm.bodyMap["audio"] is Map<*, *>)
        assertTrue(xm.bodyJson.contains("warm audiobook narrator; whisper gently"))
        assertEquals(0.7, (xm.bodyMap["temperature"] as Number).toDouble(), 1e-6)

        // Volcengine v3 & v1
        val mergedActing = acting.copy(instruction = CloudVoice.mergeInstructions(params.instructions, acting.instruction).orEmpty())
        val v3 = CloudVoice.buildVolcengineV3Request("zh_female", "正文", mergedActing, params.modelOverride, params.extraBody)
        assertEquals("custom-tts-v2", v3.model)
        @Suppress("UNCHECKED_CAST")
        val v3Req = v3.bodyMap["req_params"] as Map<String, Any?>
        assertEquals("正文", v3Req["text"])
        assertFalse(v3Req.containsKey("app"))
        assertFalse(v3Req.containsKey("user"))
        assertEquals(1.15, (v3Req["speed"] as Number).toDouble(), 1e-6)
        assertTrue((v3Req["additions"] as String).contains("warm audiobook narrator; whisper gently"))

        val v1 = CloudVoice.buildVolcengineV1Request("app1", "tok1", "zh_female", "正文", mergedActing, params)
        @Suppress("UNCHECKED_CAST")
        val v1Req = v1.bodyMap["request"] as Map<String, Any?>
        assertEquals("正文", v1Req["text"])
        assertFalse(v1Req.containsKey("app"))
        assertFalse(v1Req.containsKey("user"))
        assertEquals(0.7, (v1Req["temperature"] as Number).toDouble(), 1e-6)
        assertTrue((v1Req["extra_param"] as String).contains("warm audiobook narrator; whisper gently"))
    }

    @Test
    fun inFlightDeduplicatorSharesSingleFetchAndRespectsIndependentCancellation() = runBlocking {
        val dedup = CloudVoice.InFlightDeduplicator<String>()
        val fetchCount = AtomicInteger(0)
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<String>()

        val w1 = async(Dispatchers.IO) {
            dedup.awaitOrLaunch("cloud.openai.alloy\u0001hello") {
                fetchCount.incrementAndGet()
                started.complete(Unit)
                release.await()
            }
        }
        started.await()
        val w2 = async(Dispatchers.IO) {
            dedup.awaitOrLaunch("cloud.openai.alloy\u0001hello") {
                fetchCount.incrementAndGet()
                "should-not-run"
            }
        }

        // Give w2 a moment to join the in-flight entry, then cancel w1 only.
        kotlinx.coroutines.delay(30)
        w1.cancel()
        try {
            w1.await()
            fail("Expected w1 to cancel")
        } catch (_: CancellationException) {
            // expected
        }

        // Underlying fetch must stay alive for w2.
        assertEquals(1, fetchCount.get())
        release.complete("audio-ok")
        assertEquals("audio-ok", w2.await())
        assertEquals(1, fetchCount.get())
        assertEquals(0, dedup.activeCount())
    }

    @Test
    fun inFlightDeduplicatorCancelsUnderlyingFetchWhenAllWaitersCancel() = runBlocking {
        val dedup = CloudVoice.InFlightDeduplicator<String>()
        val started = CompletableDeferred<Unit>()
        val underlyingCancelled = CompletableDeferred<Unit>()

        val w1 = async(Dispatchers.IO) {
            dedup.awaitOrLaunch("cloud.edge.v1\u0001cancel-all") {
                started.complete(Unit)
                try {
                    kotlinx.coroutines.awaitCancellation()
                } finally {
                    underlyingCancelled.complete(Unit)
                }
            }
        }
        started.await()
        w1.cancel()
        underlyingCancelled.await()
        assertEquals(0, dedup.activeCount())
    }

    @Test
    fun writeFileAtomicallyUsesUniqueTempAndCleansUpOnFailure() {
        val dir = Files.createTempDirectory("yuyue-atomic-cache").toFile()
        try {
            val target = File(dir, "clip.mp3")
            val first = byteArrayOf(1, 2, 3, 4)
            CloudVoice.writeFileAtomically(target, first)
            assertArrayEquals(first, target.readBytes())
            assertTrue(dir.listFiles().orEmpty().none { it.name.endsWith(".tmp") })

            val updated = byteArrayOf(5, 6, 7, 8, 9)
            CloudVoice.writeFileAtomically(target, updated)
            assertArrayEquals(updated, target.readBytes())
            assertTrue(dir.listFiles().orEmpty().none { it.name.endsWith(".tmp") })

            // Target is a directory -> renameTo fails; temp file must be removed and not leaked.
            val badTarget = File(dir, "not-a-file.mp3").apply { mkdirs() }
            try {
                CloudVoice.writeFileAtomically(badTarget, updated)
                fail("Expected IOException when rename target is a directory")
            } catch (_: IOException) {
                // expected
            }
            assertTrue(badTarget.isDirectory)
            assertTrue(dir.listFiles().orEmpty().none { it.name.endsWith(".tmp") })
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun cacheExtensionsAndLooksLikeAudioSupportFlacAndOgg() {
        assertEquals(listOf("mp3", "wav", "flac", "ogg"), CloudVoice.cacheExtensions)

        val flac = ByteArray(300).apply {
            this[0] = 0x66; this[1] = 0x4C; this[2] = 0x61; this[3] = 0x43 // fLaC
        }
        val ogg = ByteArray(300).apply {
            this[0] = 0x4F; this[1] = 0x67; this[2] = 0x67; this[3] = 0x53 // OggS
        }
        val garbage = ByteArray(300) { 0x20 }
        assertTrue(CloudVoice.looksLikeAudio(flac))
        assertTrue(CloudVoice.looksLikeAudio(ogg))
        assertFalse(CloudVoice.looksLikeAudio(garbage))
        assertFalse(CloudVoice.looksLikeAudio(byteArrayOf(0x66, 0x4C, 0x61, 0x43))) // too short

        val persistent = Files.createTempDirectory("yuyue-persist").toFile()
        try {
            val flacFile = File(persistent, "local/abc123.flac").apply {
                parentFile?.mkdirs()
                writeBytes(flac)
            }
            val candidates = CloudVoice.cacheCandidates(persistent, "local", "abc123")
            val hit = candidates.firstOrNull { (file, _) -> file.exists() }
            assertEquals(flacFile to "flac", hit)

            flacFile.delete()
            val oggFile = File(persistent, "local/abc123.ogg").apply { writeBytes(ogg) }
            val hitOgg = CloudVoice.cacheCandidates(persistent, "local", "abc123")
                .firstOrNull { (file, _) -> file.exists() }
            assertEquals(oggFile to "ogg", hitOgg)
        } finally {
            persistent.deleteRecursively()
        }
    }

    @Test
    fun fishAudioV1TtsEndpointAndModelCatalogParsing() {
        assertEquals("s3-pro", CloudVoice.Provider.Fish.defaultModel)
        assertTrue(CloudVoice.isFishTtsEndpoint("https://api.fish.audio/v1/tts"))
        assertTrue(CloudVoice.isFishTtsEndpoint("https://api.fish.audio/v1/tts/"))
        assertTrue(CloudVoice.isFishTtsEndpoint("https://api.fish.audio"))
        assertTrue(CloudVoice.isFishTtsEndpoint("https://proxy.example.com/v1/tts"))
        assertFalse(CloudVoice.isFishTtsEndpoint("https://api.fish.audio/compat/v1"))
        assertFalse(CloudVoice.isFishTtsEndpoint("https://api.fish.audio/compat/v1/audio/speech"))
        assertFalse(CloudVoice.isFishTtsEndpoint("http://127.0.0.1:8000/v1"))

        assertEquals("https://api.fish.audio", CloudVoice.fishOrigin("https://api.fish.audio/v1/tts/"))
        assertEquals("https://proxy.example.com", CloudVoice.fishOrigin("https://proxy.example.com/v1/tts?x=1"))
        assertEquals("https://api.fish.audio/v1/tts", CloudVoice.normalizedBaseV1("https://api.fish.audio/v1/tts"))
        assertEquals("https://api.fish.audio/v1/tts", CloudVoice.speechEndpoint("https://api.fish.audio/v1/tts"))
        assertEquals("https://api.fish.audio/compat/v1/audio/speech", CloudVoice.speechEndpoint("https://api.fish.audio/compat/v1"))

        assertEquals("s3-pro", CloudVoice.normalizeFishTtsModel(""))
        assertEquals("s3-pro", CloudVoice.normalizeFishTtsModel("fish-audio/s3-pro"))
        assertEquals("s3-pro-free", CloudVoice.normalizeFishTtsModel("fish-audio/s3-pro:free"))
        assertEquals("drama-3", CloudVoice.normalizeFishTtsModel("drama-3"))

        val catalogJson = """
            {"data":[
              {"id":"s1"},
              {"id":"fish-audio/s3-pro"},
              {"id":"fish-audio/s3-pro:free"},
              {"id":"fish-audio/s4-pro"},
              {"id":"transcribe-2-pro"},
              {"id":"voice-design-1"},
              {"id":"live3"}
            ]}
        """.trimIndent()
        val parsed = CloudVoice.parseFishCatalogModels(catalogJson)
        assertEquals(listOf("s1", "s3-pro", "s3-pro-free", "s4-pro"), parsed)
        val merged = CloudVoice.mergedFishModels(parsed)
        assertEquals("s4-pro", merged.first())
        assertTrue(merged.contains("s3-pro"))
        assertTrue(merged.contains("drama-3"))
        assertEquals(1, merged.count { it == "s3-pro" })

        val voicesJson = """
            {"items":[
              {"_id":"v1","title":"温柔女声","type":"tts","state":"trained","tags":["female","zh"]},
              {"_id":"v2","title":"Singing","type":"svc","state":"trained"},
              {"_id":"v3","title":"Broken","type":"tts","state":"failed"}
            ]}
        """.trimIndent()
        val owned = CloudVoice.parseFishVoiceItems(voicesJson, owned = true)
        assertEquals(1, owned.size)
        assertEquals("v1", owned[0][0])
        assertEquals("温柔女声 · 我的音色", owned[0][1])
        assertEquals("", owned[0][3])
    }

    @Test
    fun fishAudioReferenceIdExtractionPaginationAndMerge() {
        assertEquals("7f92f8afb8ec43bf81429cc1c9199cb1", CloudVoice.extractFishReferenceID("7f92f8afb8ec43bf81429cc1c9199cb1"))
        assertEquals("my_speaker-01", CloudVoice.extractFishReferenceID("  \"my_speaker-01\"  "))
        assertEquals("7f92f8afb8ec43bf81429cc1c9199cb1", CloudVoice.extractFishReferenceID("reference_id=7f92f8afb8ec43bf81429cc1c9199cb1"))
        assertEquals("7f92f8afb8ec43bf81429cc1c9199cb1", CloudVoice.extractFishReferenceID("https://fish.audio/m/7f92f8afb8ec43bf81429cc1c9199cb1/"))
        assertEquals("abc123def456", CloudVoice.extractFishReferenceID("https://fish.audio/zh-CN/m/abc123def456?from=discovery"))
        assertEquals("model_42", CloudVoice.extractFishReferenceID("https://fish.audio/app/model/model_42"))
        assertEquals("m999", CloudVoice.extractFishReferenceID("https://api.fish.audio/model/m999"))
        assertEquals("custom_ref_9", CloudVoice.extractFishReferenceID("https://example.com/tts?reference_id=custom_ref_9"))
        assertEquals("", CloudVoice.extractFishReferenceID("   "))
        assertEquals("", CloudVoice.extractFishReferenceID("has space id"))
        assertEquals("", CloudVoice.extractFishReferenceID("https://fish.audio/discovery"))

        val page1Json = """
            {"total":120,"has_more":true,"items":[
              {"_id":"a1","title":"旁白男声","type":"tts","state":"trained"},
              {"_id":"a2","title":"NonTts","type":"svc","state":"trained"}
            ]}
        """.trimIndent()
        val page1 = CloudVoice.parseFishVoicePage(page1Json, owned = false, pageNumber = 1, pageSize = 50)
        assertEquals(120, page1.total)
        assertTrue(page1.hasMore)
        assertEquals(1, page1.items.size)
        assertEquals("a1", page1.items[0][0])

        val page3Json = """
            {"total":120,"items":[{"_id":"a3","title":"清朗女声","type":"tts","state":"trained"}]}
        """.trimIndent()
        val page3 = CloudVoice.parseFishVoicePage(page3Json, owned = false, pageNumber = 3, pageSize = 50)
        assertFalse(page3.hasMore)
        assertEquals(120, page3.total)

        val detail = CloudVoice.parseFishSingleVoiceItem(
            """{"_id":"ref_01","title":"温润书声","type":"tts","state":"trained"}""",
            fallbackId = "fallback",
        )
        assertEquals("ref_01", detail?.id)
        assertEquals("温润书声", detail?.title)
        assertEquals(false, detail?.rejectedNonTts)

        val nonTts = CloudVoice.parseFishSingleVoiceItem(
            """{"_id":"svc_01","title":"Sing","type":"svc","state":"trained"}""",
            fallbackId = "svc_01",
        )
        assertEquals(true, nonTts?.rejectedNonTts)

        val merged = CloudVoice.mergeFishVoiceRows(
            custom = listOf(listOf("v2", "我的自定义 V2", "", "", ""), listOf("c1", "自定义 C1", "", "", "")),
            catalog = listOf(listOf("default", "Dup", "", "", ""), listOf("v1", "社区 V1", "", "", ""), listOf("v2", "社区 V2", "", "", "")),
            includeDefault = true,
        )
        assertEquals(listOf("default", "v2", "c1", "v1"), merged.map { it[0] })
        assertEquals("我的自定义 V2", merged[1][1])
    }

    @Test
    fun extraParamTypeInferenceAndRowRoundTripAreLossless() {
        assertEquals("布尔" to true, CloudVoice.inferExtraParamValue("true", CloudVoice.ExtraParamValueType.AUTO))
        assertEquals("布尔" to false, CloudVoice.inferExtraParamValue("FALSE", CloudVoice.ExtraParamValueType.AUTO))
        assertEquals("数字" to 42L, CloudVoice.inferExtraParamValue("42", CloudVoice.ExtraParamValueType.AUTO))
        val (fLabel, fVal) = CloudVoice.inferExtraParamValue("1.25", CloudVoice.ExtraParamValueType.AUTO)
        assertEquals("数字", fLabel)
        assertEquals(1.25, (fVal as Number).toDouble(), 1e-9)
        val (objLabel, objVal) = CloudVoice.inferExtraParamValue("""{"k":1}""", CloudVoice.ExtraParamValueType.AUTO)
        assertEquals("JSON", objLabel)
        assertTrue(objVal is Map<*, *>)
        val (arrLabel, arrVal) = CloudVoice.inferExtraParamValue("[1, 2]", CloudVoice.ExtraParamValueType.AUTO)
        assertEquals("JSON", arrLabel)
        assertTrue(arrVal is List<*>)
        assertEquals("文本" to "hello", CloudVoice.inferExtraParamValue("hello", CloudVoice.ExtraParamValueType.AUTO))
        assertEquals("文本" to "{broken", CloudVoice.inferExtraParamValue("{broken", CloudVoice.ExtraParamValueType.AUTO))

        // Explicit overrides and fallbacks
        assertEquals("文本" to "123", CloudVoice.inferExtraParamValue("123", CloudVoice.ExtraParamValueType.STRING))
        assertEquals("文本" to "true", CloudVoice.inferExtraParamValue("true", CloudVoice.ExtraParamValueType.STRING))
        assertEquals("数字" to 7L, CloudVoice.inferExtraParamValue("7", CloudVoice.ExtraParamValueType.NUMBER))
        assertEquals("文本" to "not-a-num", CloudVoice.inferExtraParamValue("not-a-num", CloudVoice.ExtraParamValueType.NUMBER))
        assertEquals("布尔" to true, CloudVoice.inferExtraParamValue("true", CloudVoice.ExtraParamValueType.BOOLEAN))
        assertEquals("文本" to "yes", CloudVoice.inferExtraParamValue("yes", CloudVoice.ExtraParamValueType.BOOLEAN))

        // Parse/encode extra rows
        assertEquals(emptyList<CloudVoice.ExtraParamRow>(), CloudVoice.parseExtraParamRows("   "))
        assertNull(CloudVoice.parseExtraParamRows("[1, 2]"))
        assertNull(CloudVoice.parseExtraParamRows("{broken"))

        val srcJson = """{"speed":1.15,"seed":42,"flag":true,"numeric_str":"123","bool_str":"true","nested":{"a":1},"text":"hello"}"""
        val rows = CloudVoice.parseExtraParamRows(srcJson)!!
        assertEquals(CloudVoice.ExtraParamValueType.STRING, rows.first { it.key == "numeric_str" }.valueType)
        assertEquals(CloudVoice.ExtraParamValueType.STRING, rows.first { it.key == "bool_str" }.valueType)
        val encoded = CloudVoice.encodeExtraParamRows(rows)
        val reparsed = CloudVoice.parseOptionalJsonObject(encoded).getOrThrow()!!
        assertEquals(1.15, (reparsed["speed"] as Number).toDouble(), 1e-6)
        assertEquals(42L, reparsed["seed"])
        assertEquals(true, reparsed["flag"])
        assertEquals("123", reparsed["numeric_str"])
        assertEquals("true", reparsed["bool_str"])
        assertEquals("hello", reparsed["text"])
        assertTrue(reparsed["nested"] is Map<*, *>)

        assertEquals("", CloudVoice.encodeExtraParamRows(listOf(CloudVoice.ExtraParamRow("  ", "ignored"))))

        // Header rows round-trip
        assertEquals(emptyList<CloudVoice.HeaderRow>(), CloudVoice.parseHeaderRows(""))
        assertEquals(emptyList<CloudVoice.HeaderRow>(), CloudVoice.parseHeaderRows("{broken"))
        val headerJson = CloudVoice.encodeHeaderRows(
            listOf(
                CloudVoice.HeaderRow("X-API-Key", "secret-1"),
                CloudVoice.HeaderRow("X-Tenant", "books"),
                CloudVoice.HeaderRow("", "ignored"),
                CloudVoice.HeaderRow("X-Empty", "   "),
            ),
        )
        val parsedHeaders = CloudVoice.parseHeaderRows(headerJson)
        assertEquals(
            listOf(CloudVoice.HeaderRow("X-API-Key", "secret-1"), CloudVoice.HeaderRow("X-Tenant", "books")),
            parsedHeaders,
        )
    }

    @Test
    fun parseCurlOrJsonAndProviderCapabilitiesBehaveDeterministically() {
        val localCurl = """
            curl -X POST https://tts.local/v1/audio/speech \
              -H "Content-Type: application/json" \
              -H "Authorization: Bearer sk-ignored" \
              -H "X-API-Key: local-secret" \
              --header 'X-Trace: req-42' \
              --data-raw '{"model":"kokoro-v2","input":"should-skip","response_format":"mp3","instructions":"calm narrator","speed":1.2,"seed":7}'
        """.trimIndent()
        val localParsed = CloudVoice.parseCurlOrJson(localCurl, CloudVoice.Provider.Local)!!
        assertEquals("kokoro-v2", localParsed.modelOverride)
        assertEquals("calm narrator", localParsed.instructions)
        assertEquals("mp3", localParsed.responseFormat)
        assertEquals(
            listOf(CloudVoice.HeaderRow("X-API-Key", "local-secret"), CloudVoice.HeaderRow("X-Trace", "req-42")),
            localParsed.headers,
        )
        assertEquals(listOf("speed", "seed"), localParsed.extraRows.map { it.key })

        // Cloud provider ignores custom headers & response_format extraction, filters protected keys
        val openAiCurl = """
            curl https://api.openai.com/v1/audio/speech \
              -H "Authorization: Bearer sk-test" \
              -H "X-Custom: drop-for-cloud" \
              -d '{"model":"gpt-4o-mini-tts","voice":"alloy","input":"hello","instructions":"warm","speed":1.1}'
        """.trimIndent()
        val openAiParsed = CloudVoice.parseCurlOrJson(openAiCurl, CloudVoice.Provider.OpenAI)!!
        assertEquals("gpt-4o-mini-tts", openAiParsed.modelOverride)
        assertEquals("warm", openAiParsed.instructions)
        assertNull(openAiParsed.responseFormat)
        assertTrue(openAiParsed.headers.isEmpty())
        assertEquals(listOf("speed"), openAiParsed.extraRows.map { it.key })

        // Bare JSON on MiniMax (no cloud instructions, protects text/stream/output_format)
        val miniMaxJson = """{"model":"speech-2.8-turbo","text":"skip","stream":true,"output_format":"hex","speed":1.05}"""
        val miniMaxParsed = CloudVoice.parseCurlOrJson(miniMaxJson, CloudVoice.Provider.MiniMax)!!
        assertEquals("speech-2.8-turbo", miniMaxParsed.modelOverride)
        assertNull(miniMaxParsed.instructions)
        assertEquals(listOf("speed"), miniMaxParsed.extraRows.map { it.key })

        // Bare JSON on ElevenLabs with model_id
        val elParsed = CloudVoice.parseCurlOrJson("""{"model_id":"eleven_v3","text":"skip","seed":9}""", CloudVoice.Provider.ElevenLabs)!!
        assertEquals("eleven_v3", elParsed.modelOverride)
        assertEquals(listOf("seed"), elParsed.extraRows.map { it.key })

        // Invalid / empty inputs
        assertNull(CloudVoice.parseCurlOrJson("", CloudVoice.Provider.OpenAI))
        assertNull(CloudVoice.parseCurlOrJson("not json", CloudVoice.Provider.OpenAI))
        assertNull(CloudVoice.parseCurlOrJson("[1, 2]", CloudVoice.Provider.OpenAI))
        assertNull(CloudVoice.parseCurlOrJson("{}", CloudVoice.Provider.OpenAI))
        assertNull(CloudVoice.parseCurlOrJson("curl https://example.com", CloudVoice.Provider.Local))
        assertNull(CloudVoice.parseCurlOrJson("curl -d '{broken' https://example.com", CloudVoice.Provider.Local))

        // Provider capabilities
        val instructionCapable = setOf(
            CloudVoice.Provider.OpenAI,
            CloudVoice.Provider.Moss,
            CloudVoice.Provider.DashScope,
            CloudVoice.Provider.Gemini,
            CloudVoice.Provider.Xiaomi,
            CloudVoice.Provider.Volcengine,
        )
        for (p in CloudVoice.Provider.entries) {
            assertEquals(p in instructionCapable, p.supportsCloudInstructions)
            if (p.supportsCloudCustomAndAdvanced) {
                assertTrue("Expected presets for ${p.key}", p.modelPresets.isNotEmpty())
            } else {
                assertTrue("Expected empty presets for ${p.key}", p.modelPresets.isEmpty())
            }
        }
        assertEquals(setOf("input", "voice"), CloudVoice.protectedExtraKeys(CloudVoice.Provider.OpenAI))
        assertEquals(setOf("text", "stream", "output_format"), CloudVoice.protectedExtraKeys(CloudVoice.Provider.MiniMax))
        assertEquals(setOf("input"), CloudVoice.protectedExtraKeys(CloudVoice.Provider.Local))
    }
}
