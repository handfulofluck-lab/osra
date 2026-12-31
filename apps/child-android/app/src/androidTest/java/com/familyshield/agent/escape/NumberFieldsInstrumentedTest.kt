package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.PersistableBundle
import android.os.SystemClock
import android.text.InputType
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.Button
import android.widget.EditText
import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getAllSemanticsNodes
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.tooling.PreviewActivity
import androidx.compose.ui.viewinterop.AndroidView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.Digits
import com.familyshield.agent.security.ParentPin
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.ui.pairing.SetupPinCopy
import com.familyshield.agent.ui.pairing.SetupPinScreen
import com.familyshield.agent.ui.theme.ChildUxFlags
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #771: an Arabic or Urdu keyboard types `٠–٩` or `۰–۹`. The parent PIN opens the PIN page in every form, typed and pasted.
 * The two PIN fields of the setup and the code field of both pairing pages take the same digits and nothing else.
 *
 * [androidsOwnNumberFieldDropsThem] is the control: the field as it was before.
 */
@RunWith(AndroidJUnit4::class)
class NumberFieldsInstrumentedTest {

    private enum class Way { TYPED, PASTED }

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context: Context = instrumentation.targetContext
    private val app = context.applicationContext as Application

    @Before
    fun setUp() {
        EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
        EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_WAKEUP")
        EscapeTestSupport.seedParentCode(context, PIN)
    }

    @After
    fun tearDown() {
        ChildUxFlags.c05FirstRunEnabled = true
        EscapeTestSupport.clearParentCodeAndGrace(context)
    }

    @Test
    fun theRightPinOpensInEveryForm() {
        for (way in Way.entries) forms(PIN).forEachIndexed { form, digits ->
            TamperState.grantGrace(context, 0L)
            ActivityScenario.launchActivityForResult<TamperGuardActivity>(guard()).use { scenario ->
                scenario.pinField().run {
                    enter(digits.take(3) + "ab" + digits.drop(3), way)
                    holds("$way, form $form", digits)
                }
                scenario.onActivity { it.goOn().performClick() }
                assertEquals("$way, form $form", Activity.RESULT_OK, scenario.result.resultCode)
            }
            assertTrue("$way, form $form", TamperState.graceUntil(context) > System.currentTimeMillis())
        }
    }

    @Test
    fun aWrongPinInOtherDigitsStaysWrongAndCountsOnce() {
        ActivityScenario.launch<TamperGuardActivity>(guard()).use { scenario ->
            forms(EscapeTestSupport.wrongTestCode()).drop(1).forEachIndexed { index, digits ->
                scenario.pinField().enter(digits, if (index == 0) Way.PASTED else Way.TYPED)
                scenario.onActivity { page ->
                    page.goOn().performClick()
                    assertEquals("one try", index + 1, page.attemptStore.read().failures)
                    assertFalse("stays closed", page.isFinishing)
                }
            }
        }
        assertFalse(TamperState.graceUntil(context) > System.currentTimeMillis())
    }

    @Test
    fun parentPinField() {
        ActivityScenario.launch<TamperGuardActivity>(guard()).use { scenario ->
            scenario.pinField().run {
                takesDigitsOnly()
                canBeCorrected()
            }
        }
    }

    @Test
    fun pairingCodeField() = onPairingPage(today = true) { page ->
        await("the page is drawn") { fields(page).any { it.shownText() == START_CODE } }
        var index = -1
        onMain { index = fields(page).indexOfFirst { it.shownText() == START_CODE } }
        field(6, hidden = false, page = page, index = index).run {
            takesDigitsOnly()
            canBeCorrected()
        }
    }

    @Test
    fun pairingCodeFieldOfTheOlderPage() = onPairingPage(today = false) { page ->
        fun code() = views(page).filterIsInstance<EditText>().firstOrNull { it.text.toString() == START_CODE }
        await("the page is drawn") { code() != null }
        lateinit var view: EditText
        onMain { view = code()!! }
        field(6, view).run {
            takesDigitsOnly()
            canBeCorrected()
        }
    }

    /**
     * What every number field has to do. [text] is what stands in it; a hidden field shows only dots.
     * The messages never carry digits, so none can end up in a log.
     */
    private inner class Field(
        val max: Int,
        val hidden: Boolean,
        val text: () -> String,
        val empty: () -> Unit,
        val keyboard: () -> InputConnection?,
        val paste: () -> Unit,
    ) {
        fun enter(text: String, way: Way) {
            onMain(empty)
            await("empty") { this.text().isEmpty() }
            await("the keyboard is connected") { keyboard() != null }
            if (way == Way.PASTED) {
                onMain { copy(text) }
                onMain(paste)
            } else {
                text.forEach { key -> onMain { keyboard()!!.commitText(key.toString(), 1) } }
            }
        }

        fun holds(what: String, digits: String) =
            await(what) { text() == if (hidden) "\u2022".repeat(digits.length) else digits }

        /** All three forms and a mix, typed and pasted, with other characters between them, up to the limit. */
        fun takesDigitsOnly(then: (what: String, digits: String) -> Unit = { _, _ -> }) {
            for (way in Way.entries) forms(PIN).forEachIndexed { form, digits ->
                enter("a" + digits.take(3) + " b\u00BD" + digits.drop(3) + "z", way)
                holds("$way, form $form", digits)
                then("$way, form $form", digits)
            }
            for (way in Way.entries) {
                enter(forms(PIN)[1] + forms(PIN)[2], way)
                holds("$way, too long", (forms(PIN)[1] + forms(PIN)[2]).take(max))
            }
        }

        /** The third digit is selected and typed again, then everything is deleted. */
        fun canBeCorrected(then: (digits: String) -> Unit = {}) {
            val digits = forms(PIN)[1]
            enter(digits, Way.TYPED)
            onMain { keyboard()!!.setSelection(2, 3) }
            onMain { keyboard()!!.commitText("\u0669", 1) }
            digits.replaceRange(2, 3, "\u0669").let {
                holds("a digit in the middle", it)
                then(it)
            }
            onMain { keyboard()!!.setSelection(digits.length, digits.length) }
            for (left in digits.length - 1 downTo 0) {
                onMain { keyboard()!!.deleteSurroundingText(1, 0) }
                await("$left digits left") { text().length == left }
            }
        }
    }

    private fun field(max: Int, view: EditText) = Field(
        max = max,
        hidden = false,
        text = { view.text.toString() },
        empty = {
            view.text.clear()
            view.requestFocus()
        },
        keyboard = { view.onCreateInputConnection(EditorInfo()) },
        paste = { view.onTextContextMenuItem(android.R.id.paste) },
    )

    private fun field(max: Int, hidden: Boolean, page: View, index: Int): Field {
        fun node() = fields(page)[index]
        return Field(
            max = max,
            hidden = hidden,
            text = { node().shownText() },
            empty = {
                node().config[SemanticsActions.SetText].action!!.invoke(AnnotatedString(""))
                node().click()
            },
            keyboard = {
                if (!node().config[SemanticsProperties.Focused]) null
                else views(page).filterIsInstance<RootForTest>().firstNotNullOfOrNull { (it as View).onCreateInputConnection(EditorInfo()) }
            },
            paste = { node().config[SemanticsActions.PasteText].action!!.invoke() },
        )
    }

    @Test
    fun setupPinFields() {
        var saved: Pair<String, String>? = null
        onPage({
            SetupPinScreen(SetupPinCopy("", "", "", "PIN", "Repeat", "", "Save"), ParentPin.MAX_LENGTH) { pin, repeated ->
                saved = pin to repeated
                "refused"
            }
        }) { page ->
            fun save() = onMain {
                val words = nodes(page).first { it.config.getOrNull(SemanticsProperties.Text)?.any { text -> text.text == "Save" } == true }
                generateSequence(words) { it.parent }.first { SemanticsActions.OnClick in it.config }.click()
            }
            val both = (0..1).map { field(ParentPin.MAX_LENGTH, hidden = true, page = page, index = it) }
            both.forEachIndexed { index, field ->
                fun arrived(digits: String) {
                    save()
                    assertTrue("what the page saves", saved!!.toList()[index] == digits)
                }
                field.takesDigitsOnly { _, digits -> arrived(digits) }
                field.canBeCorrected(::arrived)
            }
        }
    }

    /** One digit in another form is still the same PIN, so the control shows that the old field, not the PIN check, lost them. */
    @Test
    fun androidsOwnNumberFieldDropsThem() {
        lateinit var old: EditText
        onPage({ AndroidView({ EditText(it).apply { inputType = InputType.TYPE_CLASS_NUMBER }.also { field -> old = field } }) }) {
            for (way in Way.entries) forms(PIN).take(3).forEachIndexed { form, digits ->
                field(ParentPin.MAX_LENGTH, old).run {
                    enter(digits, way)
                    holds("$way, form $form", if (form == 0) digits else "")
                }
                assertTrue("the PIN check takes form $form", Digits.normalize(digits) == PIN)
            }
        }
    }

    private fun nodes(root: View): List<SemanticsNode> = views(root).filterIsInstance<RootForTest>()
        .flatMap { it.semanticsOwner.getAllSemanticsNodes(mergingEnabled = false) }

    private fun fields(root: View) = nodes(root).filter { SemanticsActions.SetText in it.config }

    private fun SemanticsNode.shownText(): String = config[SemanticsProperties.EditableText].text

    private fun SemanticsNode.click() = config[SemanticsActions.OnClick].action!!.invoke()

    private fun copy(text: String) = context.getSystemService(ClipboardManager::class.java).setPrimaryClip(
        ClipData.newPlainText("", text).apply {
            description.extras = PersistableBundle().apply { putBoolean("com.android.systemui.SUPPRESS_CLIPBOARD_OVERLAY", true) }
        },
    )

    private fun views(view: View): List<View> =
        listOf(view) + if (view is ViewGroup) (0 until view.childCount).flatMap { views(view.getChildAt(it)) } else emptyList()

    private fun guard() = Intent(context, TamperGuardActivity::class.java)
        .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_SETTINGS)

    private fun ActivityScenario<TamperGuardActivity>.pinField(): Field {
        lateinit var view: EditText
        onActivity { view = views(it.window.decorView).filterIsInstance<EditText>().single() }
        awaitFocus(view)
        return field(ParentPin.MAX_LENGTH, view)
    }

    private fun TamperGuardActivity.goOn() =
        views(window.decorView).filterIsInstance<Button>().first { it.text.toString() == getString(R.string.pin_gate_continue) }

    /**
     * The code page of a phone that isn't paired, [today]'s or the older one behind the switch. A code comes back the way it
     * does after a rotation, in the state Android saves for the page, so the steps before it aren't needed.
     */
    private fun onPairingPage(today: Boolean, check: (View) -> Unit) {
        ChildUxFlags.c05FirstRunEnabled = today
        val settings = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).agentSettings()
        runBlocking { settings.clearPairing() }
        EscapeTestSupport.clearParentCodeAndGrace(context)
        val first = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java) {
            app.startActivity(
                Intent(app, PairingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        val typed = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityPostSaveInstanceState(activity: Activity, outState: Bundle) {
                if (activity === first) outState.putString("typed_pair_code", START_CODE)
            }
        }
        app.registerActivityLifecycleCallbacks(typed)
        val page = try {
            EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java) {
                instrumentation.runOnMainSync { first.recreate() }
            }
        } finally {
            app.unregisterActivityLifecycleCallbacks(typed)
        }
        try {
            awaitFocus(page.window.decorView)
            check(page.window.decorView)
        } finally {
            instrumentation.runOnMainSync { page.finish() }
        }
    }

    /** An empty page of the debug build that draws [content]. */
    private fun onPage(content: @Composable () -> Unit, check: (View) -> Unit) {
        ActivityScenario.launch<PreviewActivity>(Intent(context, PreviewActivity::class.java)).use { scenario ->
            lateinit var page: View
            scenario.onActivity {
                it.setContent(content = content)
                page = it.window.decorView
            }
            awaitFocus(page)
            await("the page is drawn") { views(page).any { it is EditText } || fields(page).isNotEmpty() }
            check(page)
        }
    }

    /** Android gives the clipboard only to a window that has the focus. */
    private fun awaitFocus(view: View) = await("the page has the focus") { view.hasWindowFocus() }

    /** Compose shows a change with the next frame, so a page is asked until it does. */
    private fun await(what: String, holds: () -> Boolean) {
        val until = SystemClock.elapsedRealtime() + EscapeTestSupport.DEFAULT_TIMEOUT_MS
        var held = false
        while (!held && SystemClock.elapsedRealtime() < until) onMain { held = holds() }
        assertTrue(what, held)
    }

    private fun onMain(step: () -> Unit) {
        var failure: Throwable? = null
        instrumentation.runOnMainSync { failure = runCatching(step).exceptionOrNull() }
        failure?.let { throw it }
        instrumentation.waitForIdleSync()
    }

    private companion object {
        const val START_CODE = "442442"
        val PIN = EscapeTestSupport.validTestCode()

        /** One PIN as an English, an Arabic and an Urdu keyboard type it, and mixed. */
        fun forms(pin: String): List<String> = listOf(
            pin,
            pin.map { '\u0660' + (it - '0') }.joinToString(""),
            pin.map { '\u06F0' + (it - '0') }.joinToString(""),
            pin.mapIndexed { i, it -> listOf('0', '\u0660', '\u06F0')[i % 3] + (it - '0') }.joinToString(""),
        )
    }
}
