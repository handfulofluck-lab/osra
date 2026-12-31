package com.familyshield.agent.escape

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.PersistableBundle
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.Button
import android.widget.EditText
import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getAllSemanticsNodes
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.tooling.PreviewActivity
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.familyshield.agent.R
import com.familyshield.agent.security.Digits
import com.familyshield.agent.security.ParentPin
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.ui.pairing.OnboardingPairingStepScreen
import com.familyshield.agent.ui.pairing.PairingStepCopy
import com.familyshield.agent.ui.pairing.SetupPinCopy
import com.familyshield.agent.ui.pairing.SetupPinScreen
import com.familyshield.agent.ui.pairing.SetupStage
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #771: an Arabic or Urdu keyboard types `٠–٩` or `۰–۹`. The parent PIN opens the PIN page in every form, typed and pasted;
 * the two PIN fields of the setup and the pairing code field take the same digits and nothing else.
 *
 * Mutant: Android's own number filter in [Digits.acceptIn] (`TYPE_CLASS_NUMBER` alone) -> the first two rows fail.
 */
@RunWith(AndroidJUnit4::class)
class NumberFieldsInstrumentedTest {

    private enum class Way { TYPED, PASTED }

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context: Context = instrumentation.targetContext

    @Before
    fun setUp() {
        EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
        EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_WAKEUP")
        EscapeTestSupport.seedParentCode(context, PIN)
    }

    @After
    fun tearDown() = EscapeTestSupport.clearParentCodeAndGrace(context)

    @Test
    fun theRightPinOpensInEveryForm() {
        for (way in Way.entries) for (digits in forms(PIN)) {
            TamperState.grantGrace(context, 0L)
            ActivityScenario.launchActivityForResult<TamperGuardActivity>(guard()).use { scenario ->
                enterPin(scenario, digits.take(3) + "ab" + digits.drop(3), way)
                scenario.onActivity { page ->
                    assertEquals("$way", digits, page.pinField().text.toString())
                    page.goOn().performClick()
                }
                assertEquals("$way $digits", Activity.RESULT_OK, scenario.result.resultCode)
            }
            assertTrue("$way $digits", TamperState.graceUntil(context) > System.currentTimeMillis())
        }
    }

    @Test
    fun aWrongPinInOtherDigitsStaysWrongAndCountsOnce() {
        ActivityScenario.launch<TamperGuardActivity>(guard()).use { scenario ->
            forms(EscapeTestSupport.wrongTestCode()).drop(1).forEachIndexed { index, digits ->
                enterPin(scenario, digits, if (index == 0) Way.PASTED else Way.TYPED)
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
    fun setupPinFieldsTakeAllThreeForms() {
        var saved: Pair<String, String>? = null
        onPage({
            SetupPinScreen(SetupPinCopy("", "", "", "PIN", "Repeat", "", "Save"), ParentPin.MAX_LENGTH) { pin, repeated ->
                saved = pin to repeated
                "refused"
            }
        }) { root ->
            for (way in Way.entries) for (digits in forms(PIN)) {
                for (index in 0..1) enter(root, index, "a" + digits.take(3) + "b½" + digits.drop(3) + "z", way)
                onMain {
                    val words = nodes(root).first { it.config.getOrNull(SemanticsProperties.Text)?.any { text -> text.text == "Save" } == true }
                    generateSequence(words) { it.parent }.first { SemanticsActions.OnClick in it.config }.click()
                }
                assertEquals("$way", digits to digits, saved)
                assertEquals(PIN, Digits.normalize(saved!!.first))
                await("hidden, and nothing more") { fields(root).all { it.shownText() == "\u2022".repeat(PIN.length) } }
            }
            enter(root, 0, forms(PIN)[1] + forms(PIN)[2], Way.PASTED)
            await("at most eight") { fields(root)[0].shownText().length == ParentPin.MAX_LENGTH }
        }
    }

    @Test
    fun pairingCodeFieldTakesAllThreeForms() {
        val code = mutableStateOf("")
        onPage({
            OnboardingPairingStepScreen(
                copy = PairingStepCopy("", SetupStage.CHILD_PHONE, "", "Code", "", "Connect", "Scan"),
                code = code.value,
                onCodeChange = { code.value = it },
                onConnect = {},
                onScanQr = {},
            )
        }) { root ->
            for (way in Way.entries) for (digits in forms(PIN)) {
                enter(root, 0, "a" + digits.take(3) + " b" + digits.drop(3) + "z", way)
                assertEquals("$way", digits, code.value)
                assertEquals(PIN, Digits.normalize(code.value))
            }
            enter(root, 0, forms(PIN)[1] + "77", Way.PASTED)
            assertEquals("six at most", forms(PIN)[1], code.value)
        }
    }

    /** Empties the field, then types or pastes [text] into it. */
    private fun enter(root: View, index: Int, text: String, way: Way) {
        onMain { fields(root)[index].config[SemanticsActions.SetText].action!!.invoke(AnnotatedString("")) }
        await("the field is empty") { fields(root)[index].shownText().isEmpty() }
        onMain { fields(root)[index].click() }
        when (way) {
            Way.TYPED -> {
                fun connection() = views(root).filterIsInstance<RootForTest>()
                    .firstNotNullOfOrNull { (it as View).onCreateInputConnection(EditorInfo()) }
                await("the keyboard is connected to the field") {
                    connection() != null && fields(root)[index].config[SemanticsProperties.Focused]
                }
                type(text) { connection()!! }
            }
            Way.PASTED -> {
                onMain { copy(text) }
                onMain { fields(root)[index].config[SemanticsActions.PasteText].action!!.invoke() }
            }
        }
    }

    private fun SemanticsNode.click() = config[SemanticsActions.OnClick].action!!.invoke()

    private fun nodes(root: View): List<SemanticsNode> = views(root).filterIsInstance<RootForTest>()
        .flatMap { it.semanticsOwner.getAllSemanticsNodes(mergingEnabled = false) }

    private fun fields(root: View) = nodes(root).filter { SemanticsActions.SetText in it.config }

    private fun SemanticsNode.shownText(): String = config[SemanticsProperties.EditableText].text

    private fun guard() = Intent(context, TamperGuardActivity::class.java)
        .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_SETTINGS)

    private fun TamperGuardActivity.pinField() = views(window.decorView).filterIsInstance<EditText>().single()

    private fun TamperGuardActivity.goOn() =
        views(window.decorView).filterIsInstance<Button>().first { it.text.toString() == getString(R.string.pin_gate_continue) }

    private fun enterPin(scenario: ActivityScenario<TamperGuardActivity>, text: String, way: Way) {
        lateinit var field: EditText
        scenario.onActivity { field = it.pinField() }
        awaitFocus(field)
        onMain {
            field.text.clear()
            field.requestFocus()
        }
        if (way == Way.TYPED) return type(text) { field.onCreateInputConnection(EditorInfo()) }
        onMain { copy(text) }
        onMain { assertTrue(field.onTextContextMenuItem(android.R.id.paste)) }
    }

    /** An empty page of the debug build that draws [content]. */
    private fun onPage(content: @Composable () -> Unit, check: (View) -> Unit) {
        ActivityScenario.launch<PreviewActivity>(Intent(context, PreviewActivity::class.java)).use { scenario ->
            lateinit var root: View
            scenario.onActivity {
                it.setContent(content = content)
                root = it.window.decorView
            }
            awaitFocus(root)
            await("the page is drawn") { fields(root).isNotEmpty() }
            check(root)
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

    /** One digit at a time, as a keyboard hands them over. */
    private fun type(text: String, connection: () -> InputConnection) =
        text.forEach { key -> onMain { assertTrue(connection().commitText(key.toString(), 1)) } }

    private fun copy(text: String) = context.getSystemService(ClipboardManager::class.java).setPrimaryClip(
        ClipData.newPlainText("", text).apply {
            description.extras = PersistableBundle().apply { putBoolean("com.android.systemui.SUPPRESS_CLIPBOARD_OVERLAY", true) }
        },
    )

    private fun views(view: View): List<View> =
        listOf(view) + if (view is ViewGroup) (0 until view.childCount).flatMap { views(view.getChildAt(it)) } else emptyList()

    private companion object {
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
