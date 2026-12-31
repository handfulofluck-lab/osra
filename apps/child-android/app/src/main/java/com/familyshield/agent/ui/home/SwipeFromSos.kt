package com.familyshield.agent.ui.home

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.gestures.ScrollableDefaults
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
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
 * For the strip that holds SOS above the tabs, outside the page that scrolls. A finger that leaves [SOS_SLIP] once is a
 * swipe for good: up or down it scrolls the [page], sideways it does nothing, and SOS doesn't open. Until then nothing here
 * takes the touch away, so the button shows as pressed and a tap is a tap.
 */
@Composable
internal fun Modifier.swipeScrolls(page: ScrollState): Modifier {
    val fling = ScrollableDefaults.flingBehavior()
    val scope = rememberCoroutineScope()
    return pointerInput(page, fling) {
        val slip = SOS_SLIP.toPx()
        awaitEachGesture {
            val began = HashMap<PointerId, Offset>()
            var swiping: PointerId? = null
            var scrolls = false
            val speed = VelocityTracker()
            do {
                // Before the button sees it.
                val event = awaitPointerEvent(PointerEventPass.Initial)
                for (finger in event.changes) {
                    if (finger.changedToDown()) began[finger.id] = finger.position
                    val way = finger.position - (began[finger.id] ?: continue)
                    if (swiping == null && way.getDistance() > slip) {
                        swiping = finger.id
                        scrolls = abs(way.y) >= abs(way.x)
                    } else if (finger.id == swiping && scrolls) {
                        page.dispatchRawDelta(-finger.positionChange().y)
                        speed.addPointerInputChange(finger)
                    }
                }
                if (swiping != null) event.changes.forEach { it.consume() }
            } while (event.changes.any { it.pressed })
            if (scrolls) {
                val left = -speed.calculateVelocity().y
                scope.launch { page.scroll { with(fling) { performFling(left) } } }
            }
        }
    }
}
