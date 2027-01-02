package com.familyshield.agent.ui.home

import android.app.Application
import android.content.ComponentName
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.compositionContext
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.familyshield.agent.ui.theme.OsraTheme
import java.util.concurrent.TimeUnit
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Real touches on the drawn home page: what a finger on "Send SOS" does. Limits: Ahmed, osra#2574 8249200722. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SosSwipeTest {
    private data class At(val x: Float, val y: Float) {
        operator fun plus(o: At) = At(x + o.x, y + o.y)
        operator fun minus(o: At) = At(x - o.x, y - o.y)
        operator fun times(n: Float) = At(x * n, y * n)
    }

    private class Home(val activity: ActivityController<ComponentActivity>, val opened: () -> Int) {
        private val density = activity.get().resources.displayMetrics.density
        private val window: View = activity.get().window.decorView

        private fun root(view: View): RootForTest? = view as? RootForTest
            ?: (view as? ViewGroup)?.let { group -> (0 until group.childCount).firstNotNullOfOrNull { root(group.getChildAt(it)) } }

        private fun nodes(from: SemanticsNode): List<SemanticsNode> = listOf(from) + from.children.flatMap(::nodes)
        private fun all() = nodes(requireNotNull(root(window)).semanticsOwner.rootSemanticsNode)

        @OptIn(ExperimentalComposeUiApi::class)
        fun settle(ms: Long = 50L) {
            Snapshot.sendApplyNotifications()
            shadowOf(Looper.getMainLooper()).idleFor(ms, TimeUnit.MILLISECONDS)
            // Nothing is drawn by itself here, so places would be the old ones after a scroll.
            root(window)?.measureAndLayoutForTest()
        }

        private val sosNode get() = all().single { node ->
            node.config.getOrNull(SemanticsActions.OnClick) != null &&
                nodes(node).any { n -> (n.config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } + n.config.getOrNull(SemanticsProperties.ContentDescription).orEmpty()).any { it.startsWith("Send SOS") } }
        }
        val middle get() = sosNode.boundsInWindow.center.let { At(it.x, it.y) }

        /** 4 dp inside the upper and the lower edge of the button. */
        val topEdge get() = At(middle.x, sosNode.boundsInWindow.top + 4 * density)
        val bottomEdge get() = At(middle.x, sosNode.boundsInWindow.bottom - 4 * density)
        fun words(text: String) = all().first { node -> node.config.getOrNull(SemanticsProperties.Text).orEmpty().any { it.text == text } }
            .boundsInWindow.center.let { At(it.x, it.y) }

        fun talkBack() = requireNotNull(sosNode.config[SemanticsActions.OnClick].action).invoke().also { settle() }

        /** To the page's end without a finger, so that nothing is moving or stretched when the first touch comes. */
        fun toEnd() {
            requireNotNull(all().firstNotNullOf { it.config.getOrNull(SemanticsActions.ScrollBy) }.action).invoke(0f, 10_000f)
            settle(2_000L)
            assertEquals("NOT MEASURED: not at the end", end, scrolled)
        }

        private val axis get() = all().mapNotNull { it.config.getOrNull(SemanticsProperties.VerticalScrollAxisRange) }.first()
        val scrolled get() = axis.value()
        val end get() = axis.maxValue()

        private var downAt = 0L
        fun send(action: Int, vararg fingers: At) {
            val now = SystemClock.uptimeMillis()
            if (action == MotionEvent.ACTION_DOWN) downAt = now
            val event = MotionEvent.obtain(
                downAt, now, action, fingers.size,
                Array(fingers.size) { MotionEvent.PointerProperties().apply { id = it; toolType = MotionEvent.TOOL_TYPE_FINGER } },
                Array(fingers.size) { i -> MotionEvent.PointerCoords().apply { x = fingers[i].x; y = fingers[i].y; pressure = 1f; size = 1f } },
                0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0,
            )
            window.dispatchTouchEvent(event)
            event.recycle()
            settle(16L)
        }

        /** The finger goes down on SOS, by each of [ways] in dp from there, and up. */
        fun finger(vararg ways: At, restMs: Long = 0L, from: At = middle) {
            send(MotionEvent.ACTION_DOWN, from)
            if (restMs > 0L) settle(restMs)
            var at = from
            for (way in ways) {
                val to = from + way * density
                for (step in 1..4) send(MotionEvent.ACTION_MOVE, at + (to - at) * (step / 4f))
                at = to
            }
            send(MotionEvent.ACTION_UP, at)
            settle(1_000L)
        }
    }

    /**
     * Compose's own dispatcher lives as long as the test process and can hang after an earlier test: then nothing scrolls and
     * no effect runs. So each page gets its own one, on the main looper.
     */
    private fun ownClock(activity: ComponentActivity) {
        val main = Handler.createAsync(Looper.getMainLooper())
        val dispatcher = object : CoroutineDispatcher() {
            override fun dispatch(context: CoroutineContext, block: Runnable) {
                main.post(block)
            }
        }
        val clock = object : MonotonicFrameClock {
            override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R = suspendCancellableCoroutine { waiting ->
                main.postDelayed({ waiting.resumeWith(runCatching { onFrame(SystemClock.uptimeMillis() * 1_000_000L) }) }, 16L)
            }
        }
        val recomposer = Recomposer(dispatcher + clock)
        CoroutineScope(dispatcher + clock).launch { recomposer.runRecomposeAndApplyChanges() }
        activity.window.decorView.compositionContext = recomposer
    }

    private fun home(language: String = "en", fontScale: Float = 2f, height: Int = 740, rows: Home.() -> Unit) {
        RuntimeEnvironment.setQualifiers("$language-w360dp-h${height}dp-xhdpi")
        RuntimeEnvironment.setFontScale(fontScale)
        val app = RuntimeEnvironment.getApplication()
        shadowOf(app.packageManager).addActivityIfNotPresent(ComponentName(app, ComponentActivity::class.java))
        val activity = Robolectric.buildActivity(ComponentActivity::class.java)
        activity.get().setTheme(android.R.style.Theme_Material_Light_NoActionBar)
        activity.create()
        ownClock(activity.get())
        var opened = 0
        activity.get().setContent {
            // As on a phone; the test system says 16 dp.
            val own = LocalViewConfiguration.current
            val phone = object : ViewConfiguration by own {
                override val touchSlop = 8f * activity.get().resources.displayMetrics.density
            }
            OsraTheme.OsraTheme(darkTheme = false) {
                CompositionLocalProvider(LocalViewConfiguration provides phone) {
                    ChildHomeScreen(copy = COPY, onCallParent = {}, onRequestMoreTime = {}, onSendSos = { opened++ }, onOpenDeviceSetup = {})
                }
            }
        }
        activity.start().resume().visible()
        try {
            Home(activity) { opened }.apply { settle(500L) }.rows()
        } finally {
            activity.pause().stop().destroy()
        }
    }

    // Mutants: Android's own limit of 8 dp instead of 24; the limit only sideways, or only up and down.
    @Test
    fun `a tap that slips up to 24 dp opens SOS every time, in both text directions`() {
        for (language in listOf("en", "ar")) home(language) {
            var taps = 0
            for (slip in listOf(0f, 10f, 14f, 18f, 20f, 23f)) for (way in listOf(At(0f, -1f), At(0f, 1f), At(1f, 0f), At(-1f, 0f))) {
                finger(way * slip)
                assertEquals("$language: slipped $slip dp to $way", ++taps, opened())
            }
            assertEquals("the page stays", 0f, scrolled)
        }
    }

    // Mutant: a tap that slips is lost now and then.
    @Test
    fun `twenty taps that slip 10 to 20 dp up and down open SOS twenty times`() = home {
        repeat(20) { finger(At(0f, (10f + it % 11) * if (it % 2 == 0) 1 else -1)) }
        assertEquals(20, opened())
    }

    // Mutant: a long press is no tap.
    @Test
    fun `a finger that rests for long before it is lifted opens SOS`() = home {
        finger(restMs = 3_000L)
        finger(At(6f, 12f), restMs = 3_000L)
        assertEquals(2, opened())
    }

    // Mutants: the swipe scrolls nothing; it scrolls the wrong way; SOS opens after it too.
    @Test
    fun `a swipe that begins on SOS scrolls the page and never opens SOS`() {
        for (language in listOf("en", "ar")) home(language) {
            assertTrue("the page is longer than its room", end > 200f)
            finger(At(0f, -120f))
            val down = scrolled
            assertTrue("$language: the page went on, $down", down > 100f)
            finger(At(0f, 60f))
            assertTrue("$language: and back, $scrolled", scrolled < down)
            repeat(20) { finger(At(0f, if (it % 2 == 0) -30f - it else 30f + it)) }
            assertEquals(0, opened())
        }
    }

    // Mutants: a page that can't go on lets the touch through; a finger that comes back is a tap again.
    @Test
    fun `at its end, at its top and with a finger that comes back a swipe stays a swipe`() = home {
        repeat(2) { finger(At(0f, 30f)) }
        assertEquals("at the top", 0f, scrolled)
        repeat(30) { if (scrolled < end) finger(At(0f, -200f)) }
        assertEquals("at the end", end, scrolled)
        repeat(2) { finger(At(0f, -30f)) }
        finger(At(0f, -40f), At(0f, 0f))
        finger(At(0f, 26f), At(0f, 0f))
        assertEquals(0, opened())
    }

    // Mutants: sideways scrolls the page; sideways is a tap.
    @Test
    fun `a swipe sideways opens nothing and scrolls nothing, also when it goes on upwards`() = home {
        for (way in listOf(30f, -30f, 100f, -100f)) finger(At(way, 0f), At(0f, 0f))
        finger(At(40f, 0f), At(40f, -100f))
        assertEquals(0, opened())
        assertEquals(0f, scrolled)
    }

    // Mutant: only the first finger is watched.
    @Test
    fun `with two fingers on SOS one that swipes is enough for a swipe`() = home {
        val first = middle
        val second = first + At(80f, 0f)
        val pointer = 1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT
        send(MotionEvent.ACTION_DOWN, first)
        send(MotionEvent.ACTION_POINTER_DOWN or pointer, first, second)
        for (step in 1..6) send(MotionEvent.ACTION_MOVE, first, second - At(0f, 30f * step))
        send(MotionEvent.ACTION_POINTER_UP or pointer, first, second - At(0f, 180f))
        send(MotionEvent.ACTION_UP, first)
        settle(500L)
        assertEquals(0, opened())
        assertTrue(scrolled > 0f)
        finger()
        assertEquals("the next tap counts", 1, opened())
    }

    // Mutant: a touch that Android takes away counts as a tap.
    @Test
    fun `a cancelled touch opens nothing, and TalkBack opens SOS directly`() = home {
        send(MotionEvent.ACTION_DOWN, middle)
        send(MotionEvent.ACTION_CANCEL, middle)
        settle(500L)
        assertEquals(0, opened())
        talkBack()
        assertEquals(1, opened())
    }

    private val everyWay = listOf(At(0f, -1f), At(0f, 1f), At(1f, 0f), At(-1f, 0f))

    // Mutant: the button in the page keeps Android's own 8 dp.
    @Test
    fun `at normal text size, inside the page, a tap that slips up to 24 dp opens SOS every time`() {
        for (language in listOf("en", "ar")) home(language, fontScale = 1f, height = 560) {
            toEnd()
            val before = scrolled
            var taps = 0
            for (slip in listOf(0f, 9f, 14f, 20f, 23f)) for (way in everyWay) {
                finger(way * slip)
                assertEquals("$language: slipped $slip dp to $way", ++taps, opened())
            }
            assertEquals("the page stays", before, scrolled)
        }
    }

    // Mutant: a finger that slips off the button is no tap (the button's own rule).
    @Test
    fun `a tap that begins 4 dp inside an edge and slips off the button opens SOS`() {
        for (text in listOf(1f, 2f)) home(fontScale = text) {
            var taps = 0
            for (slip in listOf(10f, 20f)) for (way in everyWay) for (from in listOf(topEdge, bottomEdge)) {
                finger(way * slip, from = from)
                assertEquals("text $text: slipped $slip dp to $way from $from", ++taps, opened())
            }
        }
    }

    // Mutants: the page scrolls twice as far or not at all; SOS opens after a swipe.
    @Test
    fun `at normal text size a swipe that begins on SOS scrolls the page as far as the finger goes`() = home(fontScale = 1f, height = 560) {
        toEnd()
        val before = scrolled
        assertTrue("the page can scroll, $before", before > 40f)
        send(MotionEvent.ACTION_DOWN, middle)
        var at = middle
        repeat(12) {
            at += At(0f, 10f)
            send(MotionEvent.ACTION_MOVE, at)
        }
        val slip = 24f * 2
        assertEquals("120 px without the first 24 dp", before - (120f - slip), scrolled, 11f)
        send(MotionEvent.ACTION_CANCEL, at)
        settle(500L)
        finger(At(40f, 0f), At(40f, -100f))
        repeat(20) { finger(At(0f, if (it % 2 == 0) 30f + it else -30f - it)) }
        assertEquals(0, opened())
    }

    // Mutant: the limit of 24 dp holds for the whole page.
    @Test
    fun `beside SOS the page scrolls as before, from 8 dp on`() = home(fontScale = 1f, height = 560) {
        finger(At(0f, -20f), from = words("What adults see"))
        assertTrue("scrolled $scrolled", scrolled > 0f)
        assertEquals(0, opened())
    }

    // Mutants: the speed counts from the slip on and turns round; the page doesn't go on; an older movement goes on too.
    @Test
    fun `after a quick swipe on SOS the page goes on the same way, and a new swipe takes over at once`() {
        for (steps in listOf(4, 12)) home {
            fun swipe(dp: Float, restMs: Long): Pair<Float, Float> {
                val from = middle
                send(MotionEvent.ACTION_DOWN, from)
                for (step in 1..steps) send(MotionEvent.ACTION_MOVE, from + At(0f, dp * 2 * step / steps))
                val lifted = scrolled
                send(MotionEvent.ACTION_UP, from + At(0f, dp * 2))
                settle(restMs)
                return lifted to scrolled
            }
            val (up, on) = swipe(-160f, restMs = 32L)
            assertTrue("$steps steps: $up, then $on", on > up)
            // A finger that swipes and then rests holds the page.
            val from = middle
            send(MotionEvent.ACTION_DOWN, from)
            for (step in 1..4) send(MotionEvent.ACTION_MOVE, from - At(0f, 15f * step))
            val held = scrolled
            settle(300L)
            assertEquals("$steps steps: the page went on under the finger", held, scrolled)
            send(MotionEvent.ACTION_UP, from - At(0f, 60f))
            settle(2_000L)
            val rest = scrolled
            val (down, back) = swipe(100f, restMs = 2_000L)
            assertTrue("$steps steps: $rest, down $down", down < rest)
            assertTrue("$steps steps: $down, then $back", back < down)
            assertEquals(0, opened())
        }
    }

    // Mutant: a finger that only stops the moving page opens SOS.
    @Test
    fun `a finger that stops the moving page under SOS opens nothing, the next tap does`() = home(fontScale = 1f, height = 560) {
        toEnd()
        val from = middle
        send(MotionEvent.ACTION_DOWN, from)
        for (step in 1..4) send(MotionEvent.ACTION_MOVE, from + At(0f, 25f * step))
        send(MotionEvent.ACTION_UP, from + At(0f, 100f))
        val moving = scrolled
        settle(16L)
        assertTrue("still moving: $moving, $scrolled", scrolled < moving)
        val under = middle
        send(MotionEvent.ACTION_DOWN, under)
        send(MotionEvent.ACTION_UP, under)
        settle(1_000L)
        assertEquals(0, opened())
        finger()
        assertEquals(1, opened())
    }

    // Mutants: the button never shows as pressed; it stays pressed after a swipe or a cancelled touch.
    @Test
    fun `the button is pressed until the finger is up or 24 dp away`() {
        val press = MutableInteractionSource()
        val said = ArrayList<String>()
        var taps = 0
        val activity = Robolectric.buildActivity(ComponentActivity::class.java)
        activity.get().setTheme(android.R.style.Theme_Material_Light_NoActionBar)
        activity.create()
        ownClock(activity.get())
        activity.get().setContent {
            LaunchedEffect(Unit) { press.interactions.collect { said += it.javaClass.simpleName } }
            Box(Modifier.fillMaxSize().sosTouch(rememberScrollState(), press) { taps++ })
        }
        activity.start().resume().visible()
        Home(activity) { taps }.apply {
            settle(200L)
            val from = At(200f, 200f)
            val density = activity.get().resources.displayMetrics.density
            fun said() = said.toList().also { said.clear() }
            send(MotionEvent.ACTION_DOWN, from)
            send(MotionEvent.ACTION_MOVE, from + At(0f, 23f) * density)
            assertEquals(listOf("Press"), said())
            send(MotionEvent.ACTION_MOVE, from + At(0f, 25f) * density)
            assertEquals(listOf("Cancel"), said())
            send(MotionEvent.ACTION_UP, from)
            send(MotionEvent.ACTION_DOWN, from)
            send(MotionEvent.ACTION_CANCEL, from)
            assertEquals(listOf("Press", "Cancel"), said())
            assertEquals(0, opened())
            finger(from = from)
            assertEquals(listOf("Press", "Release"), said())
            assertEquals(1, opened())
        }
        activity.pause().stop().destroy()
    }

    private companion object {
        val COPY = ChildHomeCopy(
            avatarInitial = "S", headerTitle = "Hi Sami", callParentLabel = "Call Dad", windDownBanner = null, hasDailyLimit = true,
            ringNumber = "45", ringUnit = "min", ringFraction = 0.5f, timeLeftHeadline = "45 minutes left", usedOfLimitLine = "45 of 90 minutes used",
            askMoreTimeLabel = "Ask for more time", nextLabel = "Next", nextRoutineLine = "No more routines today", bedtimeLabel = "Bedtime", bedtimeValue = "21:00",
            pendingTitle = null, pendingSentLine = null, pendingBadge = null, pendingIsWaiting = false, latestSectionLabel = "Latest", seeAllLabel = "See all",
            latestDecision = null, whatAdultsSeeTitle = "What adults see", whatAdultsSeeSubtitle = "See the list", myActivityTitle = "My activity",
            myActivitySubtitle = "Today", openLabel = "Open", sendSosLabel = "Send SOS to Dad", sendSosName = "Dad", tabTodayLabel = "Today",
            tabRequestsLabel = "Requests", tabMessagesLabel = "Messages", requestsHeaderTitle = "Requests", requestsGoesToLine = "", requestQuestionLabel = "",
            requestOptions = emptyList(), requestPreviewEyebrow = "", requestSendLabel = "", requestSendingLabel = "", requestWaitingLabel = "",
            requestsDisabledLine = "", messagesHeaderTitle = "", messagesEmptyLine = "", allDecisions = emptyList(), transparencyLines = emptyList(),
            openDeviceSetupLabel = "", activityItems = emptyList(), activityEmptyLine = "", dialogCloseLabel = "Close",
        )
    }
}
