package app.yuyue

import android.content.pm.PackageManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class AppIconTest {
    @Test
    fun allSevenIconsMatchCrossPlatformCatalog() {
        assertEquals(
            listOf("fish", "default", "night", "camel", "sage", "mist", "blush"),
            AppIconChoice.entries.map { it.id },
        )
        assertEquals(
            listOf("蓝鱼", "宣纸", "暗夜", "暖纸", "草木", "烟雨", "海棠"),
            AppIconChoice.entries.map { it.titleKey },
        )
        assertEquals(
            AppIconChoice.entries.size,
            AppIconChoice.entries.map { it.aliasName }.distinct().size,
        )
        assertEquals(listOf(AppIconChoice.Fish), AppIconChoice.entries.filter { it.isDefault })
        assertEquals(".MainActivity", AppIconChoice.Fish.aliasName)
    }

    @Test
    fun byIdRoundTripsAndFallsBackToFish() {
        for (choice in AppIconChoice.entries) {
            assertEquals(choice, AppIconChoice.byId(choice.id))
        }
        assertEquals(AppIconChoice.Fish, AppIconChoice.byId(null))
        assertEquals(AppIconChoice.Fish, AppIconChoice.byId(""))
        assertEquals(AppIconChoice.Fish, AppIconChoice.byId("unknown"))
    }

    @Test
    fun fullClassNameExpandsLeadingDot() {
        assertEquals("app.yuyue.MainActivity", AppIconChoice.fullClassName("app.yuyue", ".MainActivity"))
        assertEquals("app.yuyue.AppIconPaper", AppIconChoice.fullClassName("app.yuyue", ".AppIconPaper"))
        assertEquals("com.example.Custom", AppIconChoice.fullClassName("app.yuyue", "com.example.Custom"))
    }

    @Test
    fun isAliasEnabledHonorsManifestDefault() {
        assertTrue(AppIcon.isAliasEnabled(PackageManager.COMPONENT_ENABLED_STATE_DEFAULT, defaultEnabled = true))
        assertFalse(AppIcon.isAliasEnabled(PackageManager.COMPONENT_ENABLED_STATE_DEFAULT, defaultEnabled = false))
        assertTrue(AppIcon.isAliasEnabled(PackageManager.COMPONENT_ENABLED_STATE_ENABLED, defaultEnabled = false))
        assertFalse(AppIcon.isAliasEnabled(PackageManager.COMPONENT_ENABLED_STATE_DISABLED, defaultEnabled = true))
        assertFalse(AppIcon.isAliasEnabled(PackageManager.COMPONENT_ENABLED_STATE_DISABLED_USER, defaultEnabled = true))
        assertFalse(AppIcon.isAliasEnabled(PackageManager.COMPONENT_ENABLED_STATE_DISABLED_UNTIL_USED, defaultEnabled = true))
    }

    @Test
    fun resolveCurrentHandlesFreshInstallAlternateAndFallback() {
        // Fresh install: every alias reports COMPONENT_ENABLED_STATE_DEFAULT.
        assertEquals(
            AppIconChoice.Fish,
            AppIcon.resolveCurrent { PackageManager.COMPONENT_ENABLED_STATE_DEFAULT },
        )

        // Switched to 宣纸.
        val paperActive = AppIcon.resolveCurrent { choice ->
            when (choice) {
                AppIconChoice.Fish -> PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                AppIconChoice.Default -> PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                else -> PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
            }
        }
        assertEquals(AppIconChoice.Default, paperActive)

        // Interrupted switch where both default and alternate are still enabled: prefers the alternate.
        val bothEnabled = AppIcon.resolveCurrent { choice ->
            when (choice) {
                AppIconChoice.Sage -> PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                else -> PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
            }
        }
        assertEquals(AppIconChoice.Sage, bothEnabled)

        // All disabled defensively falls back to Fish.
        assertEquals(
            AppIconChoice.Fish,
            AppIcon.resolveCurrent { PackageManager.COMPONENT_ENABLED_STATE_DISABLED },
        )
    }

    @Test
    fun applyChoiceEnablesTargetBeforeDisablingPreviousAndSkipsRedundantWrites() {
        val states = AppIconChoice.entries.associateWith { PackageManager.COMPONENT_ENABLED_STATE_DEFAULT }.toMutableMap()
        val ops = mutableListOf<Pair<AppIconChoice, Boolean>>()
        val backend = object : AppIcon.Backend {
            override fun stateOf(choice: AppIconChoice): Int = states.getValue(choice)
            override fun setEnabled(choice: AppIconChoice, enabled: Boolean) {
                ops += choice to enabled
                states[choice] = if (enabled) {
                    PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                } else {
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                }
            }
        }

        // Selecting already-active Fish is a no-op.
        assertTrue(AppIcon.applyChoice(AppIconChoice.Fish, backend))
        assertTrue(ops.isEmpty())

        // Switching Fish -> Paper enables Paper BEFORE disabling Fish, and does not touch other aliases.
        assertTrue(AppIcon.applyChoice(AppIconChoice.Default, backend))
        assertEquals(listOf(AppIconChoice.Default to true, AppIconChoice.Fish to false), ops)
        assertEquals(AppIconChoice.Default, AppIcon.resolveCurrent { states.getValue(it) })

        // Switching Paper -> Night enables Night BEFORE disabling Paper.
        ops.clear()
        assertTrue(AppIcon.applyChoice(AppIconChoice.Night, backend))
        assertEquals(listOf(AppIconChoice.Night to true, AppIconChoice.Default to false), ops)
        assertEquals(AppIconChoice.Night, AppIcon.resolveCurrent { states.getValue(it) })

        // Switching Night -> Fish re-enables Fish BEFORE disabling Night.
        ops.clear()
        assertTrue(AppIcon.applyChoice(AppIconChoice.Fish, backend))
        assertEquals(listOf(AppIconChoice.Fish to true, AppIconChoice.Night to false), ops)
        assertEquals(AppIconChoice.Fish, AppIcon.resolveCurrent { states.getValue(it) })
    }

    @Test
    fun applyChoiceHealsDuplicateEnabledAliases() {
        val states = AppIconChoice.entries.associateWith { PackageManager.COMPONENT_ENABLED_STATE_DEFAULT }.toMutableMap()
        states[AppIconChoice.Mist] = PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        val ops = mutableListOf<Pair<AppIconChoice, Boolean>>()
        val backend = object : AppIcon.Backend {
            override fun stateOf(choice: AppIconChoice): Int = states.getValue(choice)
            override fun setEnabled(choice: AppIconChoice, enabled: Boolean) {
                ops += choice to enabled
                states[choice] = if (enabled) {
                    PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                } else {
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                }
            }
        }

        // Both Fish (DEFAULT=true) and Mist (ENABLED) are active; picking Mist disables Fish cleanly.
        assertTrue(AppIcon.applyChoice(AppIconChoice.Mist, backend))
        assertEquals(listOf(AppIconChoice.Fish to false), ops)
        assertEquals(AppIconChoice.Mist, AppIcon.resolveCurrent { states.getValue(it) })
    }

    @Test
    fun manifestDeclaresEveryLauncherAliasTargetingAppActivity() {
        val manifestFile = File("src/main/AndroidManifest.xml")
        assertTrue("Expected manifest at ${manifestFile.absolutePath}", manifestFile.isFile)
        val xml = manifestFile.readText()
        assertTrue("Real activity should be .AppActivity", xml.contains("android:name=\".AppActivity\""))

        val aliasRegex = Regex("""<activity-alias\b([^>]*)>""", RegexOption.DOT_MATCHES_ALL)
        val aliases = aliasRegex.findAll(xml).associate { m ->
            val attrs = m.groupValues[1]
            val name = Regex("""android:name="([^"]+)"""").find(attrs)?.groupValues?.get(1) ?: ""
            name to attrs
        }

        assertEquals(AppIconChoice.entries.size, aliases.size)
        for (choice in AppIconChoice.entries) {
            val attrs = aliases[choice.aliasName]
            assertTrue("Missing <activity-alias> for ${choice.aliasName}", attrs != null)
            assertTrue(
                "${choice.aliasName} must target .AppActivity",
                attrs!!.contains("android:targetActivity=\".AppActivity\""),
            )
            assertTrue(
                "${choice.aliasName} must set android:exported=\"true\"",
                attrs.contains("android:exported=\"true\""),
            )
            val expectedEnabled = if (choice.isDefault) "true" else "false"
            assertTrue(
                "${choice.aliasName} must set android:enabled=\"$expectedEnabled\"",
                attrs.contains("android:enabled=\"$expectedEnabled\""),
            )
        }
    }
}
