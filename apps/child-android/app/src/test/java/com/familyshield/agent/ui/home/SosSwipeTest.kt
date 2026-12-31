package com.familyshield.agent.ui.home

import android.app.Application
import android.content.ComponentName
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import com.familyshield.agent.ui.theme.OsraTheme
import java.util.concurrent.TimeUnit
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

        fun settle(ms: Long = 50L) = shadowOf(Looper.getMainLooper()).idleFor(ms, TimeUnit.MILLISECONDS)

        private val sosNode get() = all().single { node ->
            node.config.getOrNull(SemanticsActions.OnClick) != null &&
                nodes(node).any { n -> (n.config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } + n.config.getOrNull(SemanticsProperties.ContentDescription).orEmpty()).any { it.startsWith("Send SOS") } }
        }
        val middle get() = sosNode.boundsInWindow.center.let { At(it.x, it.y) }
        fun talkBack() = requireNotNull(sosNode.config[SemanticsActions.OnClick].action).invoke().also { settle() }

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

    private fun home(language: String = "en", fontScale: Float = 2f, rows: Home.() -> Unit) {
        RuntimeEnvironment.setQualifiers("$language-w360dp-h740dp-xhdpi")
        RuntimeEnvironment.setFontScale(fontScale)
        val app = RuntimeEnvironment.getApplication()
        shadowOf(app.packageManager).addActivityIfNotPresent(ComponentName(app, ComponentActivity::class.java))
        val activity = Robolectric.buildActivity(ComponentActivity::class.java)
        activity.get().setTheme(android.R.style.Theme_Material_Light_NoActionBar)
        activity.create()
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
        finger(At(40f, 0f), At(40f, -100f), At(0f, 0f))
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
