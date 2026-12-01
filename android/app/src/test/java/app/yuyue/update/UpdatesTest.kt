package app.yuyue.update

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.Notes
import uniffi.yuyue_core.UpdateApk
import uniffi.yuyue_core.UpdateInfo
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest

class UpdatesTest {

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    @Test
    fun validateCachedApkChecksSizeHashAndSignerAndDeletesOnMismatch() {
        val dir = Files.createTempDirectory("yuyue-updates-cache").toFile()
        try {
            val payload = "fake-apk-bytes-123456".toByteArray()
            val digest = sha256Hex(payload)

            val good = File(dir, "good.apk").apply { writeBytes(payload) }
            assertTrue(UpdateVerifier.validateCachedApk(good, payload.size.toLong(), digest.uppercase()) { true })
            assertTrue(good.exists())

            val badSigner = File(dir, "bad-signer.apk").apply { writeBytes(payload) }
            assertFalse(UpdateVerifier.validateCachedApk(badSigner, payload.size.toLong(), digest) { false })
            assertFalse("Invalid signer cached APK must be deleted", badSigner.exists())

            val badHash = File(dir, "bad-hash.apk").apply { writeBytes(payload) }
            assertFalse(UpdateVerifier.validateCachedApk(badHash, payload.size.toLong(), "0".repeat(64)) { true })
            assertFalse("Corrupt hash cached APK must be deleted", badHash.exists())

            val badSize = File(dir, "bad-size.apk").apply { writeBytes(payload) }
            assertFalse(UpdateVerifier.validateCachedApk(badSize, payload.size.toLong() + 1L, digest) { true })
            assertFalse("Wrong-size cached APK must be deleted", badSize.exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun validateForInstallReverifiesIntegrityAndSignerAndDeletesBadFile() {
        val dir = Files.createTempDirectory("yuyue-updates-install").toFile()
        try {
            val payload = "apk-content-for-install".toByteArray()
            val digest = sha256Hex(payload)

            val ok = File(dir, "ok.apk").apply { writeBytes(payload) }
            assertEquals(
                UpdateVerifier.InstallCheckResult.Ok,
                UpdateVerifier.validateForInstall(ok, payload.size.toLong(), digest) { true },
            )
            assertTrue(ok.exists())

            val wrongSigner = File(dir, "wrong-signer.apk").apply { writeBytes(payload) }
            assertEquals(
                UpdateVerifier.InstallCheckResult.WrongSigner,
                UpdateVerifier.validateForInstall(wrongSigner, payload.size.toLong(), digest) { false },
            )
            assertFalse(wrongSigner.exists())

            val tampered = File(dir, "tampered.apk").apply { writeBytes("tampered-bytes".toByteArray()) }
            assertEquals(
                UpdateVerifier.InstallCheckResult.MissingOrCorrupt,
                UpdateVerifier.validateForInstall(tampered, payload.size.toLong(), digest) { true },
            )
            assertFalse(tampered.exists())

            // Even without offer metadata, signer check still runs.
            val noOfferBadSigner = File(dir, "no-offer-bad.apk").apply { writeBytes(payload) }
            assertEquals(
                UpdateVerifier.InstallCheckResult.WrongSigner,
                UpdateVerifier.validateForInstall(noOfferBadSigner, null, null) { false },
            )
            assertFalse(noOfferBadSigner.exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun editionOfResolvesReleaseOrdinalsFromNewestFirstChangelog() {
        val versions = listOf("0.1.2", "0.1.1", "0.1.0")
        val cmp: (String, String) -> Int = { a, b ->
            val pa = a.split('.').map { it.toIntOrNull() ?: 0 }
            val pb = b.split('.').map { it.toIntOrNull() ?: 0 }
            (0 until maxOf(pa.size, pb.size)).firstNotNullOfOrNull { i ->
                val d = (pa.getOrElse(i) { 0 }).compareTo(pb.getOrElse(i) { 0 })
                if (d != 0) d else null
            } ?: 0
        }

        assertEquals(3, UpdateVerifier.editionOf("0.1.2", versions, cmp))
        assertEquals(2, UpdateVerifier.editionOf("0.1.1", versions, cmp))
        assertEquals(1, UpdateVerifier.editionOf("0.1.0", versions, cmp))
        assertEquals(4, UpdateVerifier.editionOf("0.1.3", versions, cmp))
        assertEquals(null, UpdateVerifier.editionOf("0.0.9", versions, cmp))
        assertEquals(null, UpdateVerifier.editionOf("0.1.2", emptyList(), cmp))
    }

    @Test
    fun selectApkPicksPreferredDeviceAbiAndFallsBackToUniversal() {
        val info = UpdateInfo(
            version = "0.1.11",
            code = 13uL,
            date = "2026-12-01",
            page = "https://github.com/inokoru/yuyue/releases/tag/v0.1.11",
            apk = "https://example.com/Yuyue-android.apk",
            size = 48_000_000uL,
            sha256 = "u".repeat(64),
            apks = listOf(
                UpdateApk(
                    abi = "armeabi-v7a",
                    apk = "https://example.com/Yuyue-android-armeabi-v7a.apk",
                    size = 27_000_000uL,
                    sha256 = "7".repeat(64),
                ),
                UpdateApk(
                    abi = "arm64-v8a",
                    apk = "https://example.com/Yuyue-android-arm64-v8a.apk",
                    size = 29_000_000uL,
                    sha256 = "6".repeat(64),
                ),
            ),
            changelog = "",
            notes = Notes(zh = emptyList(), en = emptyList()),
        )

        // 64-bit phone lists arm64-v8a before armeabi-v7a; must pick arm64-v8a regardless of JSON list order.
        val arm64 = UpdateVerifier.selectApk(info, listOf("arm64-v8a", "armeabi-v7a", "armeabi"))
        assertEquals("arm64-v8a", arm64.abi)
        assertEquals("https://example.com/Yuyue-android-arm64-v8a.apk", arm64.url)
        assertEquals(29_000_000L, arm64.size)
        assertEquals("6".repeat(64), arm64.sha256)

        // 32-bit device picks armeabi-v7a.
        val armv7 = UpdateVerifier.selectApk(info, listOf("armeabi-v7a", "armeabi"))
        assertEquals("armeabi-v7a", armv7.abi)
        assertEquals("https://example.com/Yuyue-android-armeabi-v7a.apk", armv7.url)
        assertEquals(27_000_000L, armv7.size)

        // Unmatched ABI (e.g. x86_64 emulator) falls back to universal APK.
        val fallback = UpdateVerifier.selectApk(info, listOf("x86_64", "x86"))
        assertEquals(null, fallback.abi)
        assertEquals("https://example.com/Yuyue-android.apk", fallback.url)
        assertEquals(48_000_000L, fallback.size)

        // Legacy update.json without per-ABI entries falls back to universal APK.
        val legacy = info.copy(apks = emptyList())
        val legacyPicked = UpdateVerifier.selectApk(legacy, listOf("arm64-v8a"))
        assertEquals(null, legacyPicked.abi)
        assertEquals("https://example.com/Yuyue-android.apk", legacyPicked.url)

        // Incomplete per-ABI entry is skipped in favor of next valid ABI.
        val brokenArm64 = info.copy(
            apks = listOf(
                UpdateApk(abi = "arm64-v8a", apk = "https://example.com/broken.apk", size = 0uL, sha256 = ""),
                UpdateApk(abi = "armeabi-v7a", apk = "https://example.com/Yuyue-android-armeabi-v7a.apk", size = 27_000_000uL, sha256 = "7".repeat(64)),
            ),
        )
        val skippedBroken = UpdateVerifier.selectApk(brokenArm64, listOf("arm64-v8a", "armeabi-v7a"))
        assertEquals("armeabi-v7a", skippedBroken.abi)
    }
}
