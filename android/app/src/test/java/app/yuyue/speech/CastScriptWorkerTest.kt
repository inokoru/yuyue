package app.yuyue.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.CastMood
import uniffi.yuyue_core.CharacterGender
import uniffi.yuyue_core.UtteranceKind

class CastScriptWorkerTest {

    @Test
    fun defaultEdgeSlotsHaveBalancedGenderAndUniqueIds() {
        val zh = CastScriptWorker.defaultEdgeZhSlots
        assertTrue(zh.size >= 8)
        assertEquals(zh.size, zh.map { it.id }.toSet().size)
        assertTrue(zh.count { it.gender == CharacterGender.M } >= 4)
        assertTrue(zh.count { it.gender == CharacterGender.F } >= 4)

        val en = CastScriptWorker.defaultEdgeEnSlots
        assertTrue(en.size >= 6)
        assertEquals(en.size, en.map { it.id }.toSet().size)
        assertTrue(en.count { it.gender == CharacterGender.M } >= 3)
        assertTrue(en.count { it.gender == CharacterGender.F } >= 3)
    }

    @Test
    fun voiceActingMapsDirectionMoodAndUtteranceKindCleanly() {
        val va = VoiceActing(
            direction = "压低声音，带着克制的冷笑",
            mood = CastMood.MOCKING,
            utteranceKind = UtteranceKind.INNER_THOUGHT,
            voicePersona = "少年男声、清朗微冷",
            prevContext = "他微微抬眼。",
        )
        val mapped = CloudVoice.Acting.from(va)
        assertNotNull(mapped)
        assertEquals("压低声音，带着克制的冷笑", mapped!!.direction)
        assertTrue(mapped.instruction.contains("压低声音，带着克制的冷笑"))
        assertTrue(mapped.instruction.contains("内心独白"))
        assertTrue(mapped.instruction.contains("少年男声"))
        assertEquals("disgusted", mapped.emotion)
        assertEquals("[sarcastically] ", mapped.head)
    }

    @Test
    fun autoAttributionPredicateRespectsDialogueCompletionAndCooldown() {
        assertTrue(CastScriptWorker.shouldAutoAttribute(hasDialogue = true, doneChunks = 0u, totalChunks = 2u, alreadyFailed = false, authBlocked = false))
        assertTrue(CastScriptWorker.shouldAutoAttribute(hasDialogue = true, doneChunks = 1u, totalChunks = 2u, alreadyFailed = false, authBlocked = false))
        assertTrue(!CastScriptWorker.shouldAutoAttribute(hasDialogue = false, doneChunks = 0u, totalChunks = 1u, alreadyFailed = false, authBlocked = false))
        assertTrue(!CastScriptWorker.shouldAutoAttribute(hasDialogue = true, doneChunks = 2u, totalChunks = 2u, alreadyFailed = false, authBlocked = false))
        assertTrue(!CastScriptWorker.shouldAutoAttribute(hasDialogue = true, doneChunks = 0u, totalChunks = 0u, alreadyFailed = false, authBlocked = false))
        assertTrue(!CastScriptWorker.shouldAutoAttribute(hasDialogue = true, doneChunks = 0u, totalChunks = 2u, alreadyFailed = true, authBlocked = false))
        assertTrue(!CastScriptWorker.shouldAutoAttribute(hasDialogue = true, doneChunks = 0u, totalChunks = 2u, alreadyFailed = false, authBlocked = true))
    }
}
