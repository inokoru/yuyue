package app.yuyue.speech

import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtException
import ai.onnxruntime.OrtProvider
import ai.onnxruntime.OrtSession
import kotlinx.coroutines.asCoroutineDispatcher
import java.io.File
import java.util.concurrent.Executors

internal object OfflineVoiceInference {
    // Preparing the next sentence has a playback deadline, even when the screen is off.
    fun dispatcher(name: String) = Executors.newSingleThreadExecutor { task ->
        Thread(task, name).apply { isDaemon = true }
    }.asCoroutineDispatcher()

    fun openSession(env: OrtEnvironment, model: File, accelerate: Boolean = false): OrtSession {
        // Leave a core for playback and the reader when there are more than two.
        val cores = Runtime.getRuntime().availableProcessors()
        val threads = minOf(cores, (cores - 1).coerceIn(2, 4))

        fun open(xnnpack: Boolean): OrtSession = OrtSession.SessionOptions().use { options ->
            options.setCPUArenaAllocator(false)
            options.setMemoryPatternOptimization(false)
            runCatching { options.addConfigEntry("session.use_env_allocators", "0") }
            options.setIntraOpNumThreads(threads)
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
