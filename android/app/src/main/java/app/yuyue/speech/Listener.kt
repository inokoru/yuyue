package app.yuyue.speech

import uniffi.yuyue_core.HeardWord
import java.io.File

/**
 * 离线语音转写统一入口（Android），底层全部由 [CohereListener]（Cohere Transcribe 2.0 Nano / Full）驱动。
 */
object Listener {

    /** True when Cohere Transcribe 2.0 is ready and supports [lang]. */
    fun preferredInstalled(dataDir: File, lang: String = "zh"): Boolean =
        CohereListener.shouldUse(dataDir, lang)

    /** True when on-demand setup for [lang] will download Cohere 2.0. */
    fun willDownloadCohere(dataDir: File, lang: String): Boolean =
        CohereListener.runtimeAvailable() &&
            CohereListener.supportsLanguage(lang) &&
            !CohereListener.installed(dataDir)

    /** Ensures Cohere Transcribe 2.0 is downloaded and verified for [lang]. */
    suspend fun ensurePreferred(dataDir: File, lang: String, progress: (Double) -> Unit) {
        if (CohereListener.shouldUse(dataDir, lang)) {
            progress(1.0)
            return
        }
        if (willDownloadCohere(dataDir, lang)) {
            CohereListener.ensure(dataDir, progress = progress)
        }
    }

    suspend fun filePreferred(
        dataDir: File,
        audio: File,
        language: String,
        offset: Double,
        vadSplit: Boolean = true,
        progress: (Double) -> Unit,
    ): List<HeardWord>? {
        if (!CohereListener.shouldUse(dataDir, language)) return null
        return CohereListener.file(dataDir, audio, language, offset, vadSplit = vadSplit, progress = progress)
    }

    suspend fun textPreferred(
        dataDir: File,
        samples: FloatArray,
        rate: Int,
        language: String,
        forceVerbatim: Boolean = true,
    ): String? {
        if (!CohereListener.shouldUse(dataDir, language)) return null
        return CohereListener.text(dataDir, samples, rate, language, forceVerbatim = forceVerbatim)
    }

    /** Word-level offline transcription for shadowing evaluation (always Verbatim with timestamps). */
    suspend fun wordsPreferred(
        dataDir: File,
        samples: FloatArray,
        rate: Int,
        language: String,
    ): List<HeardWord>? {
        if (!CohereListener.shouldUse(dataDir, language)) return null
        return CohereListener.transcribeBuffer(
            dataDir = dataDir,
            samples = samples,
            rate = rate,
            lang = language,
            forceVerbatim = true,
            wordTimestamps = true,
            vadSplit = false,
        )?.words
    }
}
