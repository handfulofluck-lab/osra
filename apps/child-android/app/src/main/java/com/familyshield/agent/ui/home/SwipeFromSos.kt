package com.familyshield.agent.ui.home

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.gestures.ScrollableDefaults
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.stopScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.changedToDown
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlinx.coroutines.launch

/**
 * A finger on SOS may slip this far, in any direction, and the tap still counts. Android's own limit is about 8 dp, and a
 * child in fear slips further. A tap that is lost costs more here than a page that starts to scroll a little later.
 */
internal val SOS_SLIP = 24.dp

/**
 * The touches of the SOS button. A finger that began on it and never left [SOS_SLIP] is a tap, also when it was lifted just
 * beside the button. One that left it once is a swipe for good: up or down it scrolls the [page], sideways it does nothing.
 *
 * It takes every touch before the page and the button's own click see it, because both give a tap up much earlier. So the
 * button shows as pressed through [press]. TalkBack and a keyboard still use the button's own click.
 */
@Composable
internal fun Modifier.sosTouch(page: ScrollState, press: MutableInteractionSource, onTap: () -> Unit): Modifier =
    touch(page, press, onTap)

/** For the strip around the button, outside the page: a swipe that begins beside the button scrolls the [page] too. */
@Composable
internal fun Modifier.swipeScrolls(page: ScrollState): Modifier = touch(page, null, null)

@Composable
private fun Modifier.touch(page: ScrollState, press: MutableInteractionSource?, onTap: (() -> Unit)?): Modifier {
    val fling = ScrollableDefaults.flingBehavior()
    val scope = rememberCoroutineScope()
    val tap by rememberUpdatedState(onTap)
    // The button first, then the strip around it: that one sees what the button has taken.
    val pass = if (press != null) PointerEventPass.Initial else PointerEventPass.Main
    return pointerInput(page, fling, press) {
        val slip = SOS_SLIP.toPx()
        awaitEachGesture {
            val began = HashMap<PointerId, Offset>()
            var swiping: PointerId? = null
            var scrolls = false
            // Someone else has this touch: the page that is still moving and stops under the finger, or Android took it away.
            var taken = false
            // From the first touch on, as the page's own swipe does it: too few places make a wrong speed, even a reversed one.
            val speeds = HashMap<PointerId, VelocityTracker>()
            var pressed: PressInteraction.Press? = null
            try {
                do {
                    val event = awaitPointerEvent(pass)
                    if (event.changes.any { it.isConsumed }) taken = true
                    if (taken) {
                        pressed?.let { press?.tryEmit(PressInteraction.Cancel(it)) }
                        pressed = null
                        continue
                    }
                    for (finger in event.changes) {
                        if (finger.changedToDown()) {
                            began[finger.id] = finger.position
                            if (pressed == null && swiping == null) {
                                pressed = PressInteraction.Press(finger.position).also { press?.tryEmit(it) }
                            }
                        }
                        speeds.getOrPut(finger.id, ::VelocityTracker).addPointerInputChange(finger)
                        val way = finger.position - (began[finger.id] ?: continue)
                        if (swiping == null && way.getDistance() > slip) {
                            swiping = finger.id
                            scrolls = abs(way.y) >= abs(way.x)
                            if (scrolls) scope.launch { page.stopScroll() }
                            pressed?.let { press?.tryEmit(PressInteraction.Cancel(it)) }
                            pressed = null
                        } else if (finger.id == swiping && scrolls) {
                            page.dispatchRawDelta(-finger.positionChange().y)
                        }
                    }
                    if (press != null || swiping != null) event.changes.forEach { it.consume() }
                } while (event.changes.any { it.pressed })
                if (!taken && swiping == null) {
                    pressed?.let { press?.tryEmit(PressInteraction.Release(it)) }
                    pressed = null
                    tap?.invoke()
                }
            } finally {
                pressed?.let { press?.tryEmit(PressInteraction.Cancel(it)) }
            }
            if (scrolls && !taken) {
                val left = -(speeds[swiping] ?: return@awaitEachGesture).calculateVelocity().y
                scope.launch { page.scroll { with(fling) { performFling(left) } } }
            }
        }
    }
}
