package com.familyshield.agent

import com.familyshield.agent.security.ParentPin
import com.familyshield.agent.setup.OnboardingPolicy
import com.familyshield.agent.ui.home.AdultsNameFormatter
import com.familyshield.agent.ui.request.AskParentPolicy
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #1148: multi-language localization parity, R9 Western-digit guard, RTL + localeConfig manifest wiring,
 * Android Lint `HardcodedText` enforcement, and no-hardcoded-UI-literal regression guard for Android child
 * (Play + Full).
 *
 * Mutants caught:
 * 1. Delete one `<string>` or `<plurals>` key or drop a `%1$s`/`%1$d` placeholder from any `values-*` file
 *    -> [every shipped locale has exact string, plural, placeholder, and full-updater parity with English] fails.
 * 2. Put an Arabic-Indic or Extended Arabic-Indic (Urdu) digit into any locale XML
 *    -> [every shipped locale has exact string, plural, placeholder, and full-updater parity with English] fails.
 * 3. Remove `android:supportsRtl="true"` or `android:localeConfig` or drop a locale from `locales_config.xml`
 *    -> [manifest declares supportsRtl and localeConfig covering every shipped locale] fails.
 * 4. Remove `error += "HardcodedText"` from `app/build.gradle.kts`
 *    -> [build gradle enables HardcodedText Android lint as an error] fails.
 * 5. Put a hardcoded `Text("Hello")` or `language == "ar"` back into an Activity/UI file
 *    -> [no UI or Activity source hardcodes user-visible Compose literals or language-equals-ar branches] fails.
 * 6. Copy an Indonesian text of 18 characters or more into `values-ms`
 *    -> [no longer text is the same in Indonesian and Malay, except the named ones] fails.
 */
class MultiLocaleStringsTest {

    /** Android resource directory qualifiers for all 6 non-default shipped locales (ADR-0042 D1: `in` for Indonesian). */
    private val translatedQualifiers = listOf("ar", "tr", "ur", "in", "ms", "fr")

    /** BCP-47 tags declared in `res/xml/locales_config.xml` (Android 13+ uses `id` while res dir is `values-in`). */
    private val expectedLocaleConfigTags = setOf("en", "ar", "tr", "ur", "id", "ms", "fr")

    /** Brand names kept only in `values/strings.xml`; `values-ar` overrides `app_name` to «أسرة للأطفال» (#1697). */
    private val defaultOnlyNonArabic = setOf("app_name", "app_name_ar", "vpn_service_name")
    private val defaultOnlyArabic = setOf("app_name_ar")

    private class ResTable(
        val strings: Map<String, String>,
        val plurals: Map<String, Map<String, String>>,
    )

    @Test
    fun `every shipped locale has exact string, plural, placeholder, and full-updater parity with English`() {
        val enMain = parseRes("src/main/res/values/strings.xml")
        val enFull = editionStrings("values")
        val nonWesternDigits = Regex("[\\u0660-\\u0669\\u06F0-\\u06F9]")

        for (qual in translatedQualifiers) {
            val expectedMainKeys = enMain.strings.keys - if (qual == "ar") defaultOnlyArabic else defaultOnlyNonArabic
            val main = parseRes("src/main/res/values-$qual/strings.xml")
            assertEquals(
                "values-$qual/strings.xml string key mismatch vs English (minus englishOnly)",
                expectedMainKeys,
                main.strings.keys,
            )
            for (key in expectedMainKeys) {
                val enVal = enMain.strings.getValue(key)
                val trVal = main.strings.getValue(key)
                assertTrue("values-$qual '$key' is blank", trVal.isNotBlank())
                assertEquals(
                    "values-$qual '$key' placeholder mismatch",
                    placeholders(enVal),
                    placeholders(trVal),
                )
                assertFalse(
                    "values-$qual '$key' contains non-Western digits (R9): $trVal",
                    nonWesternDigits.containsMatchIn(trVal),
                )
            }

            assertEquals(
                "values-$qual/strings.xml plurals key mismatch vs English",
                enMain.plurals.keys,
                main.plurals.keys,
            )
            for ((name, enForms) in enMain.plurals) {
                val trForms = main.plurals.getValue(name)
                assertTrue("values-$qual plural '$name' missing 'other'", trForms.containsKey("other"))
                val enPlaceholders = placeholders(enForms.getValue("other"))
                assertEquals(
                    "values-$qual plural '$name'[other] placeholder mismatch",
                    enPlaceholders,
                    placeholders(trForms.getValue("other")),
                )
                for ((qty, formVal) in trForms) {
                    assertTrue("values-$qual plural '$name'[$qty] is blank", formVal.isNotBlank())
                    // Singular/dual forms (e.g. Arabic one/two) may use lexical words without %1$d,
                    // but no plural form may introduce unknown placeholders or non-Western digits.
                    assertTrue(
                        "values-$qual plural '$name'[$qty] introduced unexpected placeholders",
                        enPlaceholders.containsAll(placeholders(formVal)),
                    )
                    assertFalse(
                        "values-$qual plural '$name'[$qty] contains non-Western digits (R9): $formVal",
                        nonWesternDigits.containsMatchIn(formVal),
                    )
                }
            }

            val full = editionStrings("values-$qual")
            assertEquals("full values-$qual key mismatch", enFull.keys, full.keys)
            for ((key, enVal) in enFull) {
                val trVal = full.getValue(key)
                assertTrue("full values-$qual '$key' is blank", trVal.isNotBlank())
                assertEquals(
                    "full values-$qual '$key' placeholder mismatch",
                    placeholders(enVal),
                    placeholders(trVal),
                )
                assertFalse(
                    "full values-$qual '$key' contains non-Western digits (R9): $trVal",
                    nonWesternDigits.containsMatchIn(trVal),
                )
            }
        }
    }

    /**
     * #442: the Indonesian app information texts once stood in the Malay file too, and every other check stayed green.
     * A new name on the list needs a yes from the Indonesian and Malay Bureau.
     */
    @Test
    fun `no longer text is the same in Indonesian and Malay, except the named ones`() {
        val sameInBoth = setOf(
            "disclosure_location_title",
            "setup_call_sms_done",
            "c05_checks_badge",
            "pin_gate_title",
            "c05_cat_social_media_nsfw",
            "status_missing",
        )
        val found = listOf(
            "src/main/res/values-%s/strings.xml",
            "src/full/res/values-%s/full_update_strings.xml",
            "src/full/res/values-%s/full_setup_strings.xml",
            "src/play/res/values-%s/play_disclosure_strings.xml",
        ).flatMap { path ->
            val indonesian = parseRes(path.format("in")).strings
            val malay = parseRes(path.format("ms")).strings
            indonesian.filter { (key, text) -> text.length >= 18 && malay[key] == text }.keys
        }.toSet()
        assertEquals("texts of 18 characters or more that are the same in both languages", sameInBoth, found)
    }

    @Test
    fun `manifest declares supportsRtl and localeConfig covering every shipped locale`() {
        val manifest = locate("src/main/AndroidManifest.xml").readText()
        assertTrue("AndroidManifest.xml must declare android:supportsRtl=\"true\"", manifest.contains("android:supportsRtl=\"true\""))
        assertTrue(
            "AndroidManifest.xml must declare android:localeConfig=\"@xml/locales_config\"",
            manifest.contains("android:localeConfig=\"@xml/locales_config\""),
        )

        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(locate("src/main/res/xml/locales_config.xml"))
        val nodes = doc.getElementsByTagName("locale")
        val tags = (0 until nodes.length)
            .map { (nodes.item(it) as Element).getAttribute("android:name") }
            .toSet()
        assertEquals("locales_config.xml must list every shipped locale", expectedLocaleConfigTags, tags)
    }

    @Test
    fun `build gradle enables HardcodedText Android lint as an error`() {
        val gradle = codeOnly(locate("build.gradle.kts").readText())
        assertTrue("app/build.gradle.kts must set error += \"HardcodedText\"", gradle.contains("error += \"HardcodedText\""))
        assertTrue("app/build.gradle.kts must set abortOnError = true", gradle.contains("abortOnError = true"))
    }

    @Test
    fun `no UI or Activity source hardcodes user-visible Compose literals or language-equals-ar branches`() {
        val srcRoots = listOf("src/main/java", "src/full/java", "src/play/java", "src/release/java")
            .mapNotNull { locateDirOrNull(it) }
        val composeCall = Regex("""\bText\s*\(\s*(?:text\s*=\s*)?"((?:[^"\\]|\\.)*)"""")
        val notificationCall = Regex("""\.(?:setContentTitle|setContentText)\s*\(\s*"((?:[^"\\]|\\.)*)"""")
        val toastCall = Regex("""Toast\.makeText\s*\([^,]+,\s*"((?:[^"\\]|\\.)*)"""")
        val hardcodedArabicBranch = Regex("""\.language\s*==\s*"ar"""")

        fun hasHardcodedWords(literal: String): Boolean {
            // Strip Kotlin string template expressions (${...} and $ident) so pure variable/punctuation
            // formatting like "${index + 1}. $stepText" is allowed while "Step ${index + 1}" still fails.
            val stripped = literal
                .replace(Regex("""\$\{[^}]*\}"""), "")
                .replace(Regex("""\$[A-Za-z_][A-Za-z0-9_]*"""), "")
            return Regex("""[A-Za-z]{2,}""").containsMatchIn(stripped)
        }

        val violations = mutableListOf<String>()
        for (root in srcRoots) {
            root.walkTopDown()
                .filter { it.isFile && it.extension == "kt" }
                .forEach { file ->
                    val code = codeOnly(file.readText())
                    val rel = file.relativeTo(root.parentFile.parentFile).path.replace('\\', '/')
                    if (composeCall.findAll(code).any { hasHardcodedWords(it.groupValues[1]) }) {
                        violations.add("$rel: hardcoded Compose Text literal")
                    }
                    if (notificationCall.findAll(code).any { hasHardcodedWords(it.groupValues[1]) }) {
                        violations.add("$rel: hardcoded notification title/text literal")
                    }
                    if (toastCall.findAll(code).any { hasHardcodedWords(it.groupValues[1]) }) {
                        violations.add("$rel: hardcoded Toast literal")
                    }
                    if (hardcodedArabicBranch.containsMatchIn(code)) {
                        violations.add("$rel: hardcoded locale.language == \"ar\" branch")
                    }
                }
        }
        assertTrue("Hardcoded user-visible UI literals or locale branches found: $violations", violations.isEmpty())
    }

    @Test
    fun `AdultsNameFormatter and AskParentPolicy join names using resource callbacks`() {
        val trTwo: (String, String) -> String = { a, b -> "$a ve $b" }
        val trThree: (String, String, String) -> String = { a, b, c -> "$a, $b ve $c" }
        val urTwo: (String, String) -> String = { a, b -> "$a اور $b" }
        val urThree: (String, String, String) -> String = { a, b, c -> "$a، $b اور $c" }

        assertEquals(
            "\u2068Anne\u2069 ve \u2068Baba\u2069",
            AdultsNameFormatter.format(listOf("Anne", "Baba"), "ebev.", trTwo, trThree),
        )
        assertEquals(
            "\u2068Anne\u2069, \u2068Baba\u2069 ve \u2068Teyze\u2069",
            AdultsNameFormatter.format(listOf("Anne", "Baba", "Teyze"), "ebev.", trTwo, trThree),
        )
        assertEquals(
            "\u2068امی\u2069 اور \u2068ابو\u2069",
            AskParentPolicy.formatAdults(listOf("امی", "ابو"), "والدین", urTwo, urThree),
        )
        assertEquals(
            "\u2068امی\u2069، \u2068ابو\u2069 اور \u2068خالہ\u2069",
            AskParentPolicy.formatAdults(listOf("امی", "ابو", "خالہ"), "والدین", urTwo, urThree),
        )
    }

    // Mutant: re-introducing TextDirection.Content on localized Compose copy flips Latin-leading
    // Urdu sentences ("OSRA ...") to LTR (Hydrogen #1148 Finding #1) and fails this test.
    @Test
    fun `no Compose screen uses TextDirection Content that flips Latin-leading Urdu RTL strings`() {
        val mainSrc = locateDirOrNull("src/main/java") ?: error("missing src/main/java")
        val offenders = mainSrc.walkTopDown()
            .filter { it.isFile && it.extension == "kt" }
            .filter { codeOnly(it.readText()).contains("TextDirection.Content") }
            .map { it.relativeTo(mainSrc).path.replace('\\', '/') }
            .sorted()
            .toList()
        assertTrue(
            "Found TextDirection.Content (use TextDirection.Unspecified to inherit LocalLayoutDirection; keep TextDirection.Ltr only on codes/domains): $offenders",
            offenders.isEmpty(),
        )
    }

    // Mutant: bypassing oemHintRes or ParentPin.validationReason in PairingActivity, or putting
    // hardcoded English strings back in DeviceAdminManager / GuardianAdminReceiver, fails here.
    @Test
    fun `PIN errors, OEM hints, and device-admin OS notices resolve from localized string resources`() {
        assertEquals(ParentPin.ValidationReason.TOO_SHORT, ParentPin.validationReason("472"))
        assertEquals(ParentPin.ValidationReason.TOO_LONG, ParentPin.validationReason("123456789"))
        assertEquals(ParentPin.ValidationReason.DIGITS_ONLY, ParentPin.validationReason("47a9"))
        assertEquals(ParentPin.ValidationReason.ALL_SAME_DIGIT, ParentPin.validationReason("7777"))
        assertEquals(ParentPin.ValidationReason.WEAK_PIN, ParentPin.validationReason("1234"))
        assertEquals(null, ParentPin.validationReason("4729"))
        assertEquals(null, ParentPin.validationReason("۴۷۲۹"))

        val manufacturers = listOf("Samsung", "Xiaomi", "Redmi", "POCO", "Huawei", "Honor", "Oppo", "Realme", "OnePlus")
        for (maker in manufacturers) {
            for (grant in OnboardingPolicy.Grant.entries) {
                if (OnboardingPolicy.oemHint(grant, maker) != null) {
                    assertTrue(
                        "Missing localized oemHintRes for ($grant, $maker)",
                        OnboardingPolicy.oemHintRes(grant, maker) != null,
                    )
                }
            }
        }

        val pairing = codeOnly(locate("src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText())
        assertFalse("PairingActivity must use ParentPin.validationReason + R.string.pin_error_*", pairing.contains("ParentPin.validationError("))
        assertFalse("PairingActivity must use OnboardingPolicy.oemHintRes + getString", pairing.contains("OnboardingPolicy.oemHint("))
        assertTrue(
            "PairingActivity must format ParentPin.MIN_LENGTH with OnboardingPolicy.formatWesternInt (R9)",
            pairing.contains("OnboardingPolicy.formatWesternInt(ParentPin.MIN_LENGTH)"),
        )
        assertTrue(
            "PairingActivity must format ParentPin.MAX_LENGTH with OnboardingPolicy.formatWesternInt (R9)",
            pairing.contains("OnboardingPolicy.formatWesternInt(ParentPin.MAX_LENGTH)"),
        )

        // Arabic Bureau R9 check (#1767): pin_error_too_short / pin_error_too_long use %1$s and
        // format with Western digits even under Locale("ar", "EG").
        val nonWestern = Regex("[\\u0660-\\u0669\\u06F0-\\u06F9]")
        val arEg = java.util.Locale("ar", "EG")
        val arRes = parseRes("src/main/res/values-ar/strings.xml")
        val shortMsg = String.format(arEg, arRes.strings.getValue("pin_error_too_short"), OnboardingPolicy.formatWesternInt(ParentPin.MIN_LENGTH))
        val longMsg = String.format(arEg, arRes.strings.getValue("pin_error_too_long"), OnboardingPolicy.formatWesternInt(ParentPin.MAX_LENGTH))
        assertTrue("ar_EG pin_error_too_short must contain Western '4': $shortMsg", shortMsg.contains("4"))
        assertTrue("ar_EG pin_error_too_long must contain Western '8': $longMsg", longMsg.contains("8"))
        assertFalse("ar_EG pin_error_too_short must not emit Arabic-Indic digits: $shortMsg", nonWestern.containsMatchIn(shortMsg))
        assertFalse("ar_EG pin_error_too_long must not emit Arabic-Indic digits: $longMsg", nonWestern.containsMatchIn(longMsg))

        val adminMgr = codeOnly(locate("src/main/java/com/familyshield/agent/security/DeviceAdminManager.kt").readText())
        assertTrue("DeviceAdminManager must load EXTRA_ADD_EXPLANATION from resources", adminMgr.contains("R.string.device_admin_add_explanation"))

        val receiver = codeOnly(locate("src/main/java/com/familyshield/agent/security/GuardianAdminReceiver.kt").readText())
        assertTrue("GuardianAdminReceiver.onDisableRequested must load warning from resources", receiver.contains("R.string.device_admin_disable_warning"))
    }

    /** Everything that only one edition says: Full's updater and setup texts, and the store edition's own point (#2100). */
    private fun editionStrings(folder: String): Map<String, String> =
        parseRes("src/full/res/$folder/full_update_strings.xml").strings +
            parseRes("src/full/res/$folder/full_setup_strings.xml").strings +
            parseRes("src/play/res/$folder/play_disclosure_strings.xml").strings

    private fun parseRes(relativeToModule: String): ResTable {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(locate(relativeToModule))
        val stringNodes = doc.getElementsByTagName("string")
        val pluralNodes = doc.getElementsByTagName("plurals")
        val strings = (0 until stringNodes.length)
            .map { stringNodes.item(it) as Element }
            .associate { it.getAttribute("name") to unescape(it.textContent) }
        val plurals = (0 until pluralNodes.length)
            .map { pluralNodes.item(it) as Element }
            .associate { node ->
                node.getAttribute("name") to (0 until node.childNodes.length)
                    .map { node.childNodes.item(it) }
                    .filterIsInstance<Element>()
                    .associate { it.getAttribute("quantity") to unescape(it.textContent) }
            }
        return ResTable(strings, plurals)
    }

    private fun unescape(raw: String): String = raw
        .replace("\\n", "\n")
        .replace("\\'", "'")
        .replace("\\\"", "\"")

    private fun placeholders(value: String): List<String> =
        Regex("%[0-9]+\\$[sd]").findAll(value).map { it.value }.sorted().toList()

    private fun codeOnly(source: String): String =
        source.replace(Regex("/\\*[\\s\\S]*?\\*/"), "").replace(Regex("//[^\\n]*"), "")

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isFile }
            ?: error("could not find $relativeToModule below ${working.path}")
    }

    private fun locateDirOrNull(relativeToModule: String): File? {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return listOf(File(working, relativeToModule), File(working, "app/$relativeToModule"))
            .firstOrNull { it.isDirectory }
    }
}
