package com.familyshield.agent.commands

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * How Lock's page makes room so that the child reads the headline and the first two lines below it without scrolling.
 * All values in pixels. The spaces get smaller first, then the logo picture goes, then the round lock picture. The name always stays.
 */
internal object LockPageFit {
    /** [spaces] = 1 for the usual spaces, 0 for the smallest. */
    data class Fit(val spaces: Float, val logo: Boolean, val badge: Boolean)

    /** The height with the smallest spaces: [whole] page, and from its top to the end of the reason's second line. */
    data class Smallest(val whole: Int, val reason: Int)

    /**
     * [extraSpaces] = what the usual spaces take more than the smallest; [fade] = the lower edge that fades while there
     * is more below; [smallest] measures the page with or without the two pictures.
     */
    fun choose(room: Int, extraSpaces: Int, fade: Int, smallest: (logo: Boolean, badge: Boolean) -> Smallest): Fit {
        for ((logo, badge) in listOf(true to true, false to true, false to false)) {
            val size = smallest(logo, badge)
            val spare = room - size.whole
            if (spare >= 0) return Fit(if (extraSpaces <= 0) 1f else (spare.toFloat() / extraSpaces).coerceAtMost(1f), logo, badge)
            if (size.reason <= room - fade) return Fit(0f, logo, badge)
        }
        return Fit(0f, logo = false, badge = false)
    }
}

/**
 * The part of Lock's page that scrolls. At least [room] high: what is left over stands above the badge and the footer.
 * [twoLinesOfReason] = the height of the first two lines of [reason] at a width.
 */
@Composable
internal fun LockPageColumn(
    room: Dp,
    fade: Dp,
    modifier: Modifier,
    logo: @Composable () -> Unit,
    name: @Composable () -> Unit,
    badge: @Composable () -> Unit,
    headline: @Composable () -> Unit,
    reason: @Composable () -> Unit,
    twoLinesOfReason: (width: Int) -> Int,
    rest: @Composable () -> Unit,
    footer: @Composable () -> Unit,
) {
    Layout(contents = listOf(logo, name, badge, headline, rest, footer, reason), modifier = modifier) { slots, constraints ->
        val parts = slots.map { it.single().measure(constraints.copy(minWidth = 0, minHeight = 0)) }
        val (logoPart, namePart, badgePart, headlinePart, restPart) = parts
        val (footerPart, reasonPart) = parts.drop(5)
        val twoLines = twoLinesOfReason(constraints.maxWidth)
        // Below the logo, the name, the badge, the headline, the rest. The reason stands right above the rest.
        val usual = listOf(10.dp, 24.dp, 16.dp, 8.dp, 24.dp).map { it.roundToPx() }
        val least = listOf(6.dp, 8.dp, 8.dp, 4.dp, 8.dp).map { it.roundToPx() }

        val fit = LockPageFit.choose(room.roundToPx(), usual.sum() - least.sum(), fade.roundToPx()) { withLogo, withBadge ->
            val top = (if (withLogo) logoPart.height + least[0] else 0) + namePart.height + least[1] +
                (if (withBadge) badgePart.height + least[2] else 0) + headlinePart.height
            LockPageFit.Smallest(
                whole = top + least[3] + reasonPart.height + restPart.height + least[4] + footerPart.height,
                reason = top + least[3] + twoLines,
            )
        }
        val shown = listOfNotNull(
            (logoPart to 0).takeIf { fit.logo },
            namePart to 1,
            (badgePart to 2).takeIf { fit.badge },
            headlinePart to 3,
            reasonPart to -1,
            restPart to 4,
            footerPart to -1,
        )
        fun below(gap: Int) = if (gap < 0) 0 else least[gap] + ((usual[gap] - least[gap]) * fit.spaces).toInt()
        val height = shown.sumOf { (part, gap) -> part.height + below(gap) }
        val spare = (room.roundToPx() - height).coerceAtLeast(0)
        layout(constraints.maxWidth, height + spare) {
            var y = 0
            for ((part, gap) in shown) {
                part.placeRelative((constraints.maxWidth - part.width) / 2, y)
                y += part.height + below(gap) + if (gap == 1 || gap == 4) spare / 2 else 0
            }
        }
    }
}
