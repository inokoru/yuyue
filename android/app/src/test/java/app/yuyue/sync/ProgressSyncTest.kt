package app.yuyue.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.Progress
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.compareVersions
import java.io.File
import java.nio.file.Files

class ProgressSyncTest {

    private fun progress(
        section: Int,
        sentence: Int,
        fraction: Double,
        device: String,
        deviceName: String?,
        thisDevice: Boolean,
        at: Long,
    ) = Progress(
        position = Position(section.toUInt(), sentence.toUInt()),
        fraction = fraction,
        device = device,
        deviceName = deviceName,
        thisDevice = thisDevice,
        at = at,
    )

    @Test
    fun elsewhereReturnsRemoteProgressEvenUnderWallClockSkew() {
        val here = Position(1u, 10u)
        // Remote HLC won (`thisDevice == false`) even though remote wall clock is behind ours.
        val remote = progress(
            section = 3,
            sentence = 25,
            fraction = 0.42,
            device = "dev-b",
            deviceName = "Tablet B",
            thisDevice = false,
            at = 1_000L,
        )
        val found = ProgressSync.elsewhere(remote, here, dismissedKey = null)
        assertEquals(remote, found)
    }

    @Test
    fun elsewhereSupportsBackwardJumpAndSkipsSameSpotOrOwnDevice() {
        val here = Position(5u, 20u)
        val backward = progress(2, 4, 0.15, "dev-b", "Tablet B", false, 5_000L)
        assertEquals(backward, ProgressSync.elsewhere(backward, here, null))

        val sameSpot = progress(5, 20, 0.50, "dev-b", "Tablet B", false, 6_000L)
        assertNull(ProgressSync.elsewhere(sameSpot, here, null))

        val ownLatest = progress(6, 1, 0.60, "dev-a", "Phone A", true, 7_000L)
        assertNull(ProgressSync.elsewhere(ownLatest, here, null))
    }

    @Test
    fun elsewhereRespectsDismissalUntilPeerMovesAgain() {
        val here = Position(1u, 0u)
        val first = progress(2, 10, 0.25, "dev-b", "Tablet B", false, 2_000L)
        val dismissed = ProgressSync.keyOf(first)
        assertNull(ProgressSync.elsewhere(first, here, dismissed))

        val advanced = progress(3, 5, 0.40, "dev-b", "Tablet B", false, 3_000L)
        assertEquals(advanced, ProgressSync.elsewhere(advanced, here, dismissed))
    }

    private fun repoRoot(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        while (dir != null) {
            if (File(dir, "fixtures/books/beiying.epub").isFile && File(dir, "android").isDirectory) {
                return dir
            }
            dir = dir.parentFile
        }
        error("Could not locate repo root from ${System.getProperty("user.dir")}")
    }

    private fun nativeCoreAvailable(): Boolean = try {
        compareVersions("0.1.0", "0.1.0") == 0
    } catch (_: UnsatisfiedLinkError) {
        false
    } catch (_: NoClassDefFoundError) {
        false
    }

    @Test
    fun twoAndroidDevicesSyncProgressAcrossTwoPerDeviceJsonFiles() {
        assumeTrue(
            "Host libyuyue_core not on jna.library.path; pass -Djna.library.path=<core/target/debug>",
            nativeCoreAvailable(),
        )
        val epub = File(repoRoot(), "fixtures/books/beiying.epub")
        val tmp = Files.createTempDirectory("yuyue-two-android-sync-").toFile()
        try {
            val devA = YuyueCore.open(File(tmp, "a").path, "Phone A", "android")
            val devB = YuyueCore.open(File(tmp, "b").path, "Tablet B", "android")
            val remoteFolder = mutableMapOf<String, String>()

            fun sync(core: YuyueCore) {
                val mine = core.deviceId() + ".yuyue-sync.json"
                for ((name, payload) in remoteFolder) {
                    if (name.endsWith(".yuyue-sync.json") && name != mine) {
                        core.importChangesExcept(payload, emptyList())
                    }
                }
                remoteFolder[mine] = core.exportChangesExcept("{}", emptyList())
            }

            val bookA = devA.importBook(epub.path)
            val bookB = devB.importBook(epub.path)
            assertEquals(bookA.id, bookB.id)

            // Both devices have previously opened and saved progress in the same book.
            devB.saveProgress(bookB.id, Position(1u, 1u))
            Thread.sleep(5)
            devA.saveProgress(bookA.id, Position(1u, 4u))

            sync(devA)
            sync(devB)
            // Two devices produce two separate `<deviceId>.yuyue-sync.json` files by design.
            assertEquals(2, remoteFolder.size)
            assertTrue(remoteFolder.containsKey(devA.deviceId() + ".yuyue-sync.json"))
            assertTrue(remoteFolder.containsKey(devB.deviceId() + ".yuyue-sync.json"))

            // On Device B, `progress()` keeps B's own spot while `latestProgress()` has A's newer spot.
            val mineB = devB.progress(bookB.id)
            val latestB = devB.latestProgress(bookB.id)
            assertNotNull(mineB)
            assertNotNull(latestB)
            assertEquals(Position(1u, 1u), mineB!!.position)
            assertEquals(Position(1u, 4u), latestB!!.position)
            assertFalse(latestB.thisDevice)

            val prompt = ProgressSync.elsewhere(latestB, mineB.position, dismissedKey = null)
            assertNotNull(prompt)
            assertEquals(Position(1u, 4u), prompt!!.position)

            // Jumping on Device B catches B's own progress up so the prompt clears.
            devB.saveProgress(bookB.id, prompt.position)
            val afterJump = devB.latestProgress(bookB.id)
            assertNotNull(afterJump)
            assertTrue(afterJump!!.thisDevice)
            assertNull(ProgressSync.elsewhere(afterJump, prompt.position, dismissedKey = null))

            // Both devices show each other in `devices()` with reading records populated.
            sync(devB)
            sync(devA)
            val devicesOnA = devA.devices()
            assertEquals(2, devicesOnA.size)
            val peerOnA = devicesOnA.first { !it.thisDevice }
            assertEquals("Tablet B", peerOnA.name)
            assertEquals(bookA.id, peerOnA.lastBook)
            assertNotNull(peerOnA.lastAt)
        } finally {
            tmp.deleteRecursively()
        }
    }
}
