package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.LayoutMode

class SectionPageTest {

    @Test
    fun `generationOfUrl extracts g parameter and rejects about-blank or missing generation`() {
        assertEquals(1, SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/0.html?g=1"))
        assertEquals(42, SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/3.html?g=42#fn1"))
        assertEquals(7, SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/3.html?foo=1&g=7&bar=2#"))
        assertNull(SectionPage.generationOfUrl("about:blank"))
        assertNull(SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/0.html"))
        assertNull(SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/0.html?g=abc"))
        assertNull(SectionPage.generationOfUrl(null))
        assertNull(SectionPage.generationOfUrl(""))
    }

    @Test
    fun `shouldAcceptMessage prefers posting frame href over lagging WebView url and rejects closed pages`() {
        val gen1 = "https://appassets.androidplatform.net/book/abc/s/3.html?g=1"
        val gen2 = "https://appassets.androidplatform.net/book/abc/s/3.html?g=2"

        // Frame href carries the exact posting document generation even if WebView.url still shows an older load or null.
        assertTrue(SectionPage.shouldAcceptMessage(href = gen2, webViewUrl = gen1, currentGeneration = 2, closed = false))
        assertTrue(SectionPage.shouldAcceptMessage(href = gen2, webViewUrl = null, currentGeneration = 2, closed = false))
        // Stale frame href must still be rejected even if WebView.url already updated.
        assertFalse(SectionPage.shouldAcceptMessage(href = gen1, webViewUrl = gen2, currentGeneration = 2, closed = false))
        // Legacy 1-arg bridge fallback uses webViewUrl.
        assertTrue(SectionPage.shouldAcceptMessage(href = null, webViewUrl = gen2, currentGeneration = 2, closed = false))
        assertFalse(SectionPage.shouldAcceptMessage(href = null, webViewUrl = "about:blank", currentGeneration = 2, closed = false))
        // Closed pages never accept messages.
        assertFalse(SectionPage.shouldAcceptMessage(href = gen2, webViewUrl = gen2, currentGeneration = 2, closed = true))
    }

    @Test
    fun `resolveRecoveryTarget preserves pending target before ready and scrolled sentence after ready`() {
        val pendingSentence = Target.Sentence(84, "top")
        assertEquals(
            pendingSentence,
            SectionPage.resolveRecoveryTarget(
                isReady = false,
                mode = LayoutMode.PAGINATED,
                page = 0,
                scrolledTo = null,
                pendingTarget = pendingSentence,
            ),
        )
        assertEquals(
            Target.Start,
            SectionPage.resolveRecoveryTarget(
                isReady = false,
                mode = LayoutMode.PAGINATED,
                page = 0,
                scrolledTo = null,
                pendingTarget = null,
            ),
        )
        assertEquals(
            Target.Page(5),
            SectionPage.resolveRecoveryTarget(
                isReady = true,
                mode = LayoutMode.PAGINATED,
                page = 5,
                scrolledTo = null,
                pendingTarget = null,
            ),
        )
        assertEquals(
            Target.Sentence(112, "top"),
            SectionPage.resolveRecoveryTarget(
                isReady = true,
                mode = LayoutMode.SCROLLED,
                page = 0,
                scrolledTo = 112,
                pendingTarget = null,
            ),
        )
    }

    @Test
    fun `renderer recovery policy caps consecutive retries`() {
        assertTrue(RendererRecoveryPolicy.shouldRetry(0))
        assertTrue(RendererRecoveryPolicy.shouldRetry(1))
        assertFalse(RendererRecoveryPolicy.shouldRetry(2))
        assertFalse(RendererRecoveryPolicy.shouldRetry(5))
    }

    @Test
    fun `paper texture tile sizing is quantized and bounded regardless of screen size`() {
        assertEquals(2, PaperTextureTiles.quantizeScaleHalf(0.5f))
        assertEquals(4, PaperTextureTiles.quantizeScaleHalf(2.0f))
        assertEquals(6, PaperTextureTiles.quantizeScaleHalf(3.0f))
        assertEquals(6, PaperTextureTiles.quantizeScaleHalf(4.5f))
        assertEquals(4, PaperTextureTiles.quantizeScaleHalf(Float.NaN))
        assertEquals(120, PaperTextureTiles.tilePixelSide(2))
        assertEquals(240, PaperTextureTiles.tilePixelSide(4))
        assertEquals(360, PaperTextureTiles.tilePixelSide(6))
    }

    @Test
    fun `assetFingerprint is deterministic and rewriteAppAssetUrls appends version and bypass nonce`() {
        val fp1 = SectionPage.assetFingerprint("console.log('yuyue');".toByteArray())
        val fp2 = SectionPage.assetFingerprint("console.log('yuyue');".toByteArray())
        val fp3 = SectionPage.assetFingerprint("console.log('changed');".toByteArray())
        assertEquals(fp1, fp2)
        assertTrue(fp1.isNotEmpty())
        assertTrue(fp1 != fp3)

        val rawHtml = """
            <head><link rel="stylesheet" href="/app/reader.css"></head>
            <body><script src="/app/reader.js"></script></body>
        """.trimIndent()
        val versioned = SectionPage.rewriteAppAssetUrls(rawHtml, cssVersion = "a1b2", jsVersion = "c3d4", bypassNonce = 0)
        assertTrue(versioned.contains("href=\"/app/reader.css?v=a1b2\""))
        assertTrue(versioned.contains("src=\"/app/reader.js?v=c3d4\""))

        val bypassed = SectionPage.rewriteAppAssetUrls(rawHtml, cssVersion = "a1b2", jsVersion = "c3d4", bypassNonce = 7)
        assertTrue(bypassed.contains("href=\"/app/reader.css?v=a1b2&r=7\""))
        assertTrue(bypassed.contains("src=\"/app/reader.js?v=c3d4&r=7\""))

        // Generation extraction still parses g= when &r= cache-bypass parameter is appended.
        assertEquals(7, SectionPage.generationOfUrl("https://appassets.androidplatform.net/book/abc/s/12.html?g=7&r=7"))
    }

    @Test
    fun `ready probe policy distinguishes broken script, zero viewport, loading fonts, and stalled relayout`() {
        // Finished page without window.yy -> immediate stall reload (e.g. corrupt script cache).
        assertEquals(
            ReadyProbePolicy.Action.ReloadStalled,
            ReadyProbePolicy.decide(
                ReadyProbePolicy.Snapshot(
                    hasYy = false,
                    hasReadyAttr = false,
                    viewportWidth = 393,
                    viewportHeight = 852,
                    fontsLoading = false,
                    pageFinished = true,
                ),
                attempt = 0,
            ),
        )
        // Unfinished cold load without window.yy waits once, then reloads.
        assertEquals(
            ReadyProbePolicy.Action.Wait(ReadyProbePolicy.RETRY_WAIT_MS),
            ReadyProbePolicy.decide(
                ReadyProbePolicy.Snapshot(
                    hasYy = false,
                    hasReadyAttr = false,
                    viewportWidth = 393,
                    viewportHeight = 852,
                    fontsLoading = false,
                    pageFinished = false,
                ),
                attempt = 0,
            ),
        )
        assertEquals(
            ReadyProbePolicy.Action.ReloadStalled,
            ReadyProbePolicy.decide(
                ReadyProbePolicy.Snapshot(
                    hasYy = false,
                    hasReadyAttr = false,
                    viewportWidth = 393,
                    viewportHeight = 852,
                    fontsLoading = false,
                    pageFinished = false,
                ),
                attempt = 1,
            ),
        )
        // Zero/tiny viewport waits for layout bounds before nudging, and caps attempts.
        assertEquals(
            ReadyProbePolicy.Action.WaitViewport(ReadyProbePolicy.VIEWPORT_WAIT_MS),
            ReadyProbePolicy.decide(
                ReadyProbePolicy.Snapshot(
                    hasYy = true,
                    hasReadyAttr = false,
                    viewportWidth = 0,
                    viewportHeight = 0,
                    fontsLoading = false,
                    pageFinished = true,
                ),
                attempt = 0,
            ),
        )
        assertEquals(
            ReadyProbePolicy.Action.ReloadStalled,
            ReadyProbePolicy.decide(
                ReadyProbePolicy.Snapshot(
                    hasYy = true,
                    hasReadyAttr = false,
                    viewportWidth = 1,
                    viewportHeight = 1,
                    fontsLoading = false,
                    pageFinished = true,
                ),
                attempt = ReadyProbePolicy.MAX_PROBE_ATTEMPTS,
            ),
        )
        // Fonts still loading wait once, then nudge relayout on the next attempt.
        assertEquals(
            ReadyProbePolicy.Action.Wait(ReadyProbePolicy.RETRY_WAIT_MS),
            ReadyProbePolicy.decide(
                ReadyProbePolicy.Snapshot(
                    hasYy = true,
                    hasReadyAttr = false,
                    viewportWidth = 393,
                    viewportHeight = 852,
                    fontsLoading = true,
                    pageFinished = true,
                ),
                attempt = 0,
            ),
        )
        assertEquals(
            ReadyProbePolicy.Action.NudgeRelayout(ReadyProbePolicy.RETRY_WAIT_MS),
            ReadyProbePolicy.decide(
                ReadyProbePolicy.Snapshot(
                    hasYy = true,
                    hasReadyAttr = false,
                    viewportWidth = 393,
                    viewportHeight = 852,
                    fontsLoading = false,
                    pageFinished = true,
                ),
                attempt = 1,
            ),
        )
        assertEquals(
            ReadyProbePolicy.Action.ReloadStalled,
            ReadyProbePolicy.decide(
                ReadyProbePolicy.Snapshot(
                    hasYy = true,
                    hasReadyAttr = true,
                    viewportWidth = 393,
                    viewportHeight = 852,
                    fontsLoading = false,
                    pageFinished = true,
                ),
                attempt = ReadyProbePolicy.MAX_PROBE_ATTEMPTS,
            ),
        )
    }
}
