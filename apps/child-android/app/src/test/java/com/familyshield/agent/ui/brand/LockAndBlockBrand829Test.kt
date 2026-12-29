package com.familyshield.agent.ui.brand

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #829 (UI/UX Bureau U30, Arabic Language Bureau 6899192481 / 7488502589):
 * verifies the brand block, 56 dp state badge, calm non-red styling, plain non-clickable domain,
 * byte-for-byte EN/AR strings, and BRAND.md §7 slogan scope across the Android child app.
 *
 * Mutants:
 * - rewording the EN/AR slogan or emergency note fails [EN and AR U30 strings match Bureau copy byte for byte];
 * - reintroducing hardcoded red or `palette.danger` on `LockActivity`/`BlockedAppScreen`/`OsraBrandChrome` fails
 *   [lock and block screens never draw red];
 * - making `osratech.com` clickable or launching a browser intent in `OsraBrandChrome` fails
 *   [footer domain is plain non-clickable text];
 * - adding `brand_slogan` or `OsraSloganFooter` to `TamperGuardActivity`, `RingActivity`, or `SosActivity` fails
 *   [slogan stays out of PIN gate, ring, and SOS screens];
 * - dropping `OsraTheme.OsraTheme`, `OsraBrandTile`, `OsraBrandName`, `OsraStateBadge`, or `OsraSloganFooter` from `LockActivity`
 *   or `BlockActivity` fails [lock and block screens wire U30 brand chrome on OsraTheme].
 */
class LockAndBlockBrand829Test {

    @Test
    fun `EN and AR U30 strings match Bureau copy byte for byte`() {
        val en = strings("values/strings.xml")
        val ar = strings("values-ar/strings.xml")

        assertEquals("OSRA", en["brand_header"])
        assertEquals("OSRA · أسرة", ar["brand_header"])

        assertEquals("Safe devices, peaceful homes.", en["brand_slogan"])
        assertEquals("أجهزة آمنة، وبيوت مطمئنة.", ar["brand_slogan"])

        assertEquals("osratech.com", en["brand_domain"])
        assertEquals("osratech.com", ar["brand_domain"])

        assertEquals("Emergency calls still work.", en["lock_emergency_note"])
        assertEquals("تظل مكالمات الطوارئ متاحة.", ar["lock_emergency_note"])
    }

    @Test
    fun `lock and block screens never draw red`() {
        val lock = codeOnly(readMain("java/com/familyshield/agent/commands/LockActivity.kt"))
        val blockScreen = codeOnly(readMain("java/com/familyshield/agent/ui/block/BlockedAppScreen.kt"))
        val blockActivity = codeOnly(readMain("java/com/familyshield/agent/enforcement/BlockActivity.kt"))
        val brandChrome = codeOnly(readMain("java/com/familyshield/agent/ui/brand/OsraBrandChrome.kt"))

        for ((name, src) in listOf(
            "LockActivity" to lock,
            "BlockedAppScreen" to blockScreen,
            "BlockActivity" to blockActivity,
            "OsraBrandChrome" to brandChrome,
        )) {
            assertFalse("$name must not use palette.danger", src.contains("palette.danger"))
            assertFalse("$name must not use hardcoded red 0xFFEF4444", src.contains("0xFFEF4444", ignoreCase = true))
            assertFalse("$name must not use hardcoded light red 0xFFFCA5A5", src.contains("0xFFFCA5A5", ignoreCase = true))
        }
    }

    @Test
    fun `footer domain is plain non-clickable text`() {
        val chrome = codeOnly(readMain("java/com/familyshield/agent/ui/brand/OsraBrandChrome.kt"))
        assertFalse("OsraBrandChrome must never be clickable", chrome.contains(".clickable"))
        assertFalse("OsraBrandChrome must never open a URI", chrome.contains("LocalUriHandler"))
        assertFalse("OsraBrandChrome must never use LinkAnnotation", chrome.contains("LinkAnnotation"))
        assertFalse("OsraBrandChrome must never launch ACTION_VIEW", chrome.contains("ACTION_VIEW"))
        assertTrue("domain text stays LTR", chrome.contains("TextDirection.Ltr"))
        assertTrue("40 dp border hairline present", chrome.contains(".width(40.dp)") && chrome.contains(".background(palette.border)"))
    }

    @Test
    fun `lock and block screens wire U30 brand chrome on OsraTheme`() {
        val lock = codeOnly(readMain("java/com/familyshield/agent/commands/LockActivity.kt"))
        val block = codeOnly(readMain("java/com/familyshield/agent/enforcement/BlockActivity.kt"))
        val c02 = codeOnly(readMain("java/com/familyshield/agent/ui/block/BlockedAppScreen.kt"))

        assertTrue("LockActivity must wrap content in OsraTheme", lock.contains("OsraTheme.OsraTheme(darkTheme = darkTheme)"))
        assertTrue(
            "LockActivity must render the brand tile and name with brand_header",
            lock.contains("logo = { OsraBrandTile(size = 72.dp, cornerRadius = 20.dp) }") &&
                lock.contains("name = { OsraBrandName(stringResource(R.string.brand_header)) }"),
        )
        assertTrue("LockActivity must render OsraStateBadge", lock.contains("OsraStateBadge(iconRes = stateIcon)"))
        assertTrue("LockActivity must select lock and internet-paused state drawables", lock.contains("R.drawable.ic_state_lock_24") && lock.contains("R.drawable.ic_state_internet_paused_24"))
        assertTrue("LockActivity must render OsraEmergencyNoteBox", lock.contains("OsraEmergencyNoteBox(text = stringResource(R.string.lock_emergency_note))"))
        assertTrue("LockActivity must render OsraSloganFooter", lock.contains("OsraSloganFooter(") && lock.contains("R.string.brand_slogan") && lock.contains("R.string.brand_domain"))
        assertFalse("LockActivity must not hardcode legacy dark background 0xFF131318", lock.contains("0xFF131318", ignoreCase = true))

        assertTrue("BlockActivity C-02 must use brand_header", block.contains("brandLabel = getString(R.string.brand_header)"))
        assertTrue("BlockActivity C-02 must pass brand_slogan and brand_domain", block.contains("slogan = getString(R.string.brand_slogan)") && block.contains("domain = getString(R.string.brand_domain)"))
        assertTrue("BlockActivity legacy BlockScreen must render OsraBrandBlock and OsraSloganFooter", block.contains("OsraBrandBlock(") && block.contains("OsraSloganFooter("))
        assertFalse("BlockActivity must not hardcode legacy dark background 0xFF131318", block.contains("0xFF131318", ignoreCase = true))

        assertTrue("BlockedAppScreen must render OsraBrandTile", c02.contains("OsraBrandTile("))
        assertTrue("BlockedAppScreen must render OsraSloganFooter under emergencyNote", c02.substringAfter("copy.emergencyNote").contains("OsraSloganFooter("))
    }

    @Test
    fun `slogan stays out of PIN gate, ring, and SOS screens`() {
        for (path in listOf(
            "java/com/familyshield/agent/security/TamperGuardActivity.kt",
            "java/com/familyshield/agent/commands/RingActivity.kt",
            "java/com/familyshield/agent/sos/SosActivity.kt",
        )) {
            val src = codeOnly(readMain(path))
            assertFalse("$path must not show brand_slogan", src.contains("brand_slogan"))
            assertFalse("$path must not render OsraSloganFooter", src.contains("OsraSloganFooter"))
        }
    }

    @Test
    fun `BRAND doc records the slogan and its allowed and disallowed surfaces`() {
        val brandMd = findRepoRoot().resolve("docs/design/BRAND.md").readText()
        assertTrue("BRAND.md must add Slogan section", brandMd.contains("## 7. Slogan"))
        assertTrue("BRAND.md must state English slogan", brandMd.contains("Safe devices, peaceful homes."))
        assertTrue("BRAND.md must state Arabic slogan", brandMd.contains("أجهزة آمنة، وبيوت مطمئنة."))
        assertTrue("BRAND.md must ban slogan on PIN gate, ring, and SOS", brandMd.contains("TamperGuardActivity") && brandMd.contains("RingActivity") && brandMd.contains("SosActivity"))
    }

    private fun readMain(relative: String): String =
        findAppSrcMain().resolve(relative).readText()

    private fun strings(relativeToRes: String): Map<String, String> {
        val file = findAppSrcMain().resolve("res/$relativeToRes")
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
        val nodes = doc.getElementsByTagName("string")
        return (0 until nodes.length)
            .map { nodes.item(it) as Element }
            .associate { it.getAttribute("name") to it.textContent.replace("\\'", "'") }
    }

    private fun codeOnly(source: String): String =
        source.replace(Regex("/\\*.*?\\*/", RegexOption.DOT_MATCHES_ALL), "")
            .lines()
            .joinToString("\n") { it.substringBefore("//") }

    private fun findAppSrcMain(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val direct = File(dir, "src/main")
            if (direct.isDirectory) return direct
            val nested = File(dir, "app/src/main")
            if (nested.isDirectory) return nested
            dir = dir.parentFile
        }
        error("Could not locate app/src/main from ${System.getProperty("user.dir")}")
    }

    private fun findRepoRoot(): File {
        var dir: File? = findAppSrcMain()
        while (dir != null) {
            if (File(dir, "docs/design/BRAND.md").isFile) return dir
            dir = dir.parentFile
        }
        error("Could not locate docs/design/BRAND.md")
    }
}
