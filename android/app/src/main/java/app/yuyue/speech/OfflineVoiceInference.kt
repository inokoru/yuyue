package app.yuyue.speech

import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtException
import ai.onnxruntime.OrtProvider
import ai.onnxruntime.OrtSession
import android.app.ActivityManager
import android.content.Context
import app.yuyue.YuyueApp
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.suspendCancellableCoroutine
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal object OfflineVoiceInference {
    internal const val MEMORY_ARENA_MIN_RAM_BYTES = 5_500_000_000L

    // Preparing the next sentence has a playback deadline, even when the screen is off.
    fun dispatcher(name: String) = Executors.newSingleThreadExecutor { task ->
        Thread(task, name).apply { isDaemon = true }
    }.asCoroutineDispatcher()

    // Leave cores for audio playback and the UI, and stay within the big-core cluster on 8-core SoCs.
    internal fun inferenceThreads(cores: Int = Runtime.getRuntime().availableProcessors()): Int {
        val safeCores = cores.coerceAtLeast(1)
        return minOf(safeCores, (safeCores - 1).coerceIn(2, 4))
    }

    internal fun shouldEnableMemoryArena(totalMemBytes: Long): Boolean =
        totalMemBytes >= MEMORY_ARENA_MIN_RAM_BYTES

    private fun deviceTotalMemoryBytes(): Long = runCatching {
        val am = YuyueApp.instance.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val info = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(info)
        info.totalMem
    }.getOrDefault(0L)

    /**
     * Runs a blocking native synthesis call so coroutine cancellation immediately invokes [onCancel]
     * from the cancelling thread instead of waiting for the full sentence to finish synthesizing.
     */
    internal suspend fun <T> runCancellable(onCancel: () -> Unit, block: () -> T): T =
        suspendCancellableCoroutine { continuation ->
            val finished = AtomicBoolean(false)
            continuation.invokeOnCancellation {
                if (!finished.get()) runCatching(onCancel)
            }
            if (!continuation.isActive) {
                finished.set(true)
                return@suspendCancellableCoroutine
            }
            val result = try {
                runCatching(block)
            } finally {
                finished.set(true)
            }
            continuation.resumeWith(result)
        }

    fun openSession(
        env: OrtEnvironment,
        model: File,
        accelerate: Boolean = false,
        totalMemBytes: Long = deviceTotalMemoryBytes(),
    ): OrtSession {
        val threads = inferenceThreads()
        val enableArena = shouldEnableMemoryArena(totalMemBytes)

        fun open(xnnpack: Boolean): OrtSession = OrtSession.SessionOptions().use { options ->
            options.setCPUArenaAllocator(enableArena)
            options.setMemoryPatternOptimization(enableArena)
            if (!enableArena) {
                runCatching { options.addConfigEntry("session.use_env_allocators", "0") }
            }
            options.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            options.setIntraOpNumThreads(threads)
            options.setInterOpNumThreads(1)
            if (xnnpack) {
                // XNNPACK has its own pool and the CPU pool still handles unsupported operators.
                options.addConfigEntry("session.intra_op.allow_spinning", "0")
                options.addXnnpack(mapOf("intra_op_num_threads" to threads.toString()))
            }
            env.createSession(model.path, options)
        }

        if (accelerate && OrtProvider.XNNPACK in OrtEnvironment.getAvailableProviders()) {
            try {
                return open(xnnpack = true)
            } catch (error: OrtException) {
                android.util.Log.w("OfflineVoiceInference", "Could not open ${model.name} with XNNPACK. Retrying on CPU.", error)
            }
        }
        return open(xnnpack = false)
    }
}
