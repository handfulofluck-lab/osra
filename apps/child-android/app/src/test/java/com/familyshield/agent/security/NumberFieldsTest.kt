package com.familyshield.agent.security

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.text.InputType
import android.text.method.PasswordTransformationMethod
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.EditText
import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getAllSemanticsNodes
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.tooling.PreviewActivity
import androidx.compose.ui.viewinterop.AndroidView
import com.familyshield.agent.ui.pairing.OnboardingPairingStepScreen
import com.familyshield.agent.ui.pairing.PairingStepCopy
import com.familyshield.agent.ui.pairing.SetupPinCopy
import com.familyshield.agent.ui.pairing.SetupPinScreen
import com.familyshield.agent.ui.pairing.SetupStage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.android.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Duration

/**
 * #771: an Arabic or Urdu keyboard types `٠–٩` or `۰–۹`. Every number field takes them, typed and pasted, and nothing else.
 *
 * Mutants: Android's own number filter in [Digits.acceptIn]; one form missing; no filter in a setup field; the length
 * counted before letters are dropped; a text keyboard.
 * `NumberFieldsInstrumentedTest` repeats this on the real pages of a phone and opens the PIN page with the real PIN.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class NumberFieldsTest {

    private enum class Way { TYPED, PASTED }

    private val context: Context = RuntimeEnvironment.getApplication()

    @Test
    fun plainFields() {
        val hiddenNumber = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD
        for ((type, max) in listOf(hiddenNumber to ParentPin.MAX_LENGTH, InputType.TYPE_CLASS_NUMBER to 6)) {
            val view = EditText(context)
            Digits.acceptIn(view, type, max)
            field(max, view).run {
                takesDigitsOnly()
                canBeCorrected()
            }
            assertEquals("a number pad", type, view.inputType)
            assertEquals("hidden", type == hiddenNumber, view.transformationMethod is PasswordTransformationMethod)
            assertEquals("one line", 1, view.maxLines)
        }
    }

    @Test
    fun pairingCodeField() {
        val code = mutableStateOf("")
        onPage({
            OnboardingPairingStepScreen(
                copy = PairingStepCopy("", SetupStage.CHILD_PHONE, "", "Code", "", "Connect", "Scan"),
                code = code.value,
                onCodeChange = { code.value = it },
                onConnect = {},
                onScanQr = {},
            )
        }) { page ->
            field(6, hidden = false, page = page, index = 0).run {
                takesDigitsOnly()
                canBeCorrected()
            }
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

    /**
     * An empty page of the debug build that draws [content]. It has a frame clock of its own: Compose's own one belongs to
     * the first test of a JVM and draws nothing after that.
     */
    private fun onPage(content: @Composable () -> Unit, check: (View) -> Unit) {
        val clock = object : MonotonicFrameClock {
            override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R {
                delay(16)
                return onFrame(System.nanoTime())
            }
        }
        val main = CoroutineScope(Handler(Looper.getMainLooper()).asCoroutineDispatcher() + clock)
        val drawing = Recomposer(main.coroutineContext)
        main.launch { drawing.runRecomposeAndApplyChanges() }
        val controller = Robolectric.buildActivity(PreviewActivity::class.java, Intent()).setup()
        controller.get().setContent(drawing, content)
        onMain {}
        check(controller.get().window.decorView)
        controller.pause().stop().destroy()
        drawing.cancel()
        main.cancel()
    }

    private fun await(what: String, holds: () -> Boolean) = assertTrue(what, holds())

    /** A blinking cursor asks for frames for ever, so only a few are drawn. */
    private fun onMain(step: () -> Unit) {
        step()
        Snapshot.sendApplyNotifications()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(64))
    }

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
