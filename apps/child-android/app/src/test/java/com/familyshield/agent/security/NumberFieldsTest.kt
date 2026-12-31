package com.familyshield.agent.security

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.PersistableBundle
import android.os.Looper
import android.text.InputFilter
import android.text.InputType
import android.text.method.PasswordTransformationMethod
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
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
import com.familyshield.agent.ui.pairing.OnboardingPairingStepScreen
import com.familyshield.agent.ui.pairing.PairingStepCopy
import com.familyshield.agent.ui.pairing.SetupPinCopy
import com.familyshield.agent.ui.pairing.SetupPinScreen
import com.familyshield.agent.ui.pairing.SetupStage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowChoreographer
import java.time.Duration

/**
 * #771: an Arabic or Urdu keyboard types `٠–٩` or `۰–۹`. Every number field takes them, typed and pasted, and nothing else.
 *
 * Mutants: Android's own number filter in [Digits.acceptIn]; one form missing; no filter in a setup field; a text keyboard.
 * `NumberFieldsInstrumentedTest` repeats this on a phone and opens the page with the real PIN.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class NumberFieldsTest {

    private enum class Way { TYPED, PASTED }

    private val context: Context = RuntimeEnvironment.getApplication()

    @Test
    fun parentPinFieldTakesAllThreeForms() {
        val type = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD
        val field = EditText(context)
        Digits.acceptIn(field, type)
        field.filters = arrayOf(InputFilter.LengthFilter(ParentPin.MAX_LENGTH))
        for (way in Way.entries) for (digits in forms(PIN)) {
            field.text.clear()
            val text = digits.take(3) + "ab" + digits.drop(3)
            if (way == Way.TYPED) {
                type(text) { field.onCreateInputConnection(EditorInfo()) }
            } else {
                copy(text)
                field.onTextContextMenuItem(android.R.id.paste)
            }
            assertEquals("$way", digits, field.text.toString())
        }
        field.setText("1".repeat(20))
        assertEquals(ParentPin.MAX_LENGTH, field.text.length)
        assertEquals("a number pad", type, field.inputType)
        assertTrue("hidden", field.transformationMethod is PasswordTransformationMethod)
        assertEquals("one line", 1, field.maxLines)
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
                onMain { fields(root).forEach { assertEquals("hidden", "\u2022".repeat(PIN.length), it.shownText()) } }
            }
            enter(root, 0, forms(PIN)[1] + forms(PIN)[2], Way.PASTED)
            onMain { assertEquals("at most eight", ParentPin.MAX_LENGTH, fields(root)[0].shownText().length) }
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
        onMain { fields(root)[index].click() }
        when (way) {
            Way.TYPED -> type(text) {
                views(root).filterIsInstance<RootForTest>().firstNotNullOf { (it as View).onCreateInputConnection(EditorInfo()) }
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

    private fun onPage(content: @Composable () -> Unit, check: (View) -> Unit) {
        ShadowChoreographer.setPaused(true)
        ShadowChoreographer.setFrameDelay(Duration.ofMillis(16))
        val controller = Robolectric.buildActivity(PreviewActivity::class.java, Intent()).setup()
        controller.get().setContent(content = content)
        onMain {}
        check(controller.get().window.decorView)
        controller.pause().stop().destroy()
    }

    /** A blinking cursor asks for frames for ever, so only a few are drawn. */
    private fun onMain(step: () -> Unit) {
        step()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(64))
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
        const val PIN = "246813"

        /** One PIN as an English, an Arabic and an Urdu keyboard type it, and mixed. */
        fun forms(pin: String): List<String> = listOf(
            pin,
            pin.map { '\u0660' + (it - '0') }.joinToString(""),
            pin.map { '\u06F0' + (it - '0') }.joinToString(""),
            pin.mapIndexed { i, it -> listOf('0', '\u0660', '\u06F0')[i % 3] + (it - '0') }.joinToString(""),
        )
    }
}
