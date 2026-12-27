package com.familyshield.agent.commands

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import com.familyshield.agent.ui.theme.OsraTheme

private val TILE = 92.dp
private val TILE_EDGE = 8.dp
private const val NAME_LINES = 2

/** How the allowed apps stand on Lock's page: [columns] in a row, each [tile] pixels wide. */
internal data class LockAllowedAppsGrid(val columns: Int, val tile: Int) {
    companion object {
        /**
         * Three in a row as long as every name stands whole in its tile, else two, else one. Letters never get smaller.
         * [widest] = how wide a tile grows for large text, [nameFits] = every name fits a tile of that width.
         */
        fun of(width: Int, gap: Int, widest: Int, nameFits: (tile: Int) -> Boolean): LockAllowedAppsGrid {
            for (columns in 3 downTo 1) {
                val tile = minOf(widest, (width - gap * (columns - 1)) / columns)
                if (nameFits(tile)) return LockAllowedAppsGrid(columns, tile)
            }
            return LockAllowedAppsGrid(1, width)
        }
    }
}

/** The allowed apps on Lock's page. A name is never broken inside a word: with large text fewer apps share a row. */
@Composable
internal fun LockAllowedApps(apps: List<AlwaysAllowedShortcut>, onOpen: (packageId: String) -> Unit) {
    val nameStyle = MaterialTheme.typography.labelMedium.copy(textDirection = TextDirection.Unspecified)
    val names = rememberTextMeasurer()
    Layout(
        content = { apps.forEach { app -> AllowedAppIconTile(app, nameStyle) { onOpen(app.packageId) } } },
        modifier = Modifier.fillMaxWidth(),
    ) { tiles, constraints ->
        val gap = 12.dp.roundToPx()
        val rowGap = 8.dp.roundToPx()
        val width = constraints.maxWidth
        fun nameFits(name: String, tile: Int): Boolean {
            val space = tile - 2 * TILE_EDGE.roundToPx()
            if (space <= 0) return false
            val drawn = names.measure(name, nameStyle, maxLines = NAME_LINES, constraints = Constraints(maxWidth = space))
            return !drawn.didOverflowHeight && drawn.multiParagraph.intrinsics.minIntrinsicWidth <= space
        }
        val grid = LockAllowedAppsGrid.of(width, gap, widest = (TILE * maxOf(1f, fontScale)).roundToPx()) { tile ->
            apps.all { nameFits(it.label, tile) }
        }
        val rows = tiles.chunked(grid.columns).map { row ->
            val height = row.maxOf { it.maxIntrinsicHeight(grid.tile) }
            row.map { it.measure(Constraints.fixed(grid.tile, height)) }
        }
        layout(width, rows.sumOf { it.first().height } + rowGap * rows.size) {
            var y = rowGap / 2
            rows.forEach { row ->
                val start = (width - row.size * grid.tile - gap * (row.size - 1)) / 2
                row.forEachIndexed { i, tile -> tile.placeRelative(start + i * (grid.tile + gap), y) }
                y += row.first().height + rowGap
            }
        }
    }
}

@Composable
private fun AllowedAppIconTile(
    app: AlwaysAllowedShortcut,
    nameStyle: TextStyle,
    onClick: () -> Unit,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val tileShape = RoundedCornerShape(radii.card)
    val tileBorder = BorderStroke(
        1.dp,
        if (palette.cardBorder == OsraTheme.Transparent) palette.border else palette.cardBorder,
    )
    Surface(
        modifier = Modifier
            .heightIn(min = TILE)
            .clip(tileShape)
            .clickable(role = Role.Button, onClick = onClick),
        shape = tileShape,
        color = palette.card,
        border = tileBorder,
    ) {
        Column(
            modifier = Modifier.padding(horizontal = TILE_EDGE, vertical = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            if (app.icon != null) {
                Image(
                    bitmap = app.icon,
                    contentDescription = null,
                    modifier = Modifier.size(48.dp).clip(RoundedCornerShape(radii.control)),
                )
            } else {
                val initial = app.label.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "?"
                Box(
                    modifier = Modifier
                        .size(48.dp)
                        .clip(RoundedCornerShape(radii.control))
                        .background(palette.tint),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = initial,
                        style = MaterialTheme.typography.titleMedium,
                        color = palette.primary,
                    )
                }
            }
            Spacer(modifier = Modifier.height(6.dp))
            Text(
                text = app.label,
                style = nameStyle,
                color = palette.ink,
                textAlign = TextAlign.Center,
                maxLines = NAME_LINES,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
