package com.familyshield.agent.ui.brand

import androidx.annotation.DrawableRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.familyshield.agent.R
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens

/**
 * Shared U30 (#829) brand chrome for the Android child lock and block screen family.
 *
 * All colours and radii come from the active [OsraTheme] locals (never hardcoded light/dark tokens
 * and never red). The footer domain is always plain non-clickable text: a link on a lock screen is
 * an escape door.
 *
 * Slogan scope (`docs/design/BRAND.md` §7): used on `LockActivity` and `BlockActivity` only; never
 * on the parent PIN gate (`TamperGuardActivity`), ring screen (`RingActivity`), or SOS (`SosActivity`).
 */
@Composable
fun OsraBrandTile(
    size: Dp = 72.dp,
    cornerRadius: Dp = 20.dp,
    modifier: Modifier = Modifier,
) {
    // BRAND.md §1-§2: the mark sits inside its flavour icon ground (Play light tint, Full dark ink)
    // and never mirrors in RTL.
    Box(
        modifier = modifier
            .size(size)
            .clip(RoundedCornerShape(cornerRadius))
            .background(colorResource(id = R.color.ic_app_background)),
        contentAlignment = Alignment.Center,
    ) {
        Image(
            painter = painterResource(id = R.drawable.ic_app_foreground),
            contentDescription = null,
            modifier = Modifier.size(size),
        )
    }
}

/**
 * U30 top brand block: 72 dp icon tile (corner 20 dp) with the approved `brand_header` label
 * (`OSRA` in English, `OSRA · أسرة` in Arabic) directly below it in `cardTitle` (17/22/700).
 */
@Composable
fun OsraBrandBlock(
    brandLabel: String,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier,
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        OsraBrandTile(size = 72.dp, cornerRadius = 20.dp)
        OsraBrandName(brandLabel)
    }
}

/** The name below the icon tile of [OsraBrandBlock]. */
@Composable
fun OsraBrandName(brandLabel: String) {
    Text(
        text = brandLabel,
        style = MaterialTheme.typography.titleMedium.copy(
            textDirection = TextDirection.Unspecified,
        ),
        color = OsraTheme.LocalOsraPalette.current.ink,
        textAlign = TextAlign.Center,
    )
}

/**
 * U30 centre state badge: 56 dp circle on `palette.tint` holding one line glyph in `palette.primary`.
 */
@Composable
fun OsraStateBadge(
    @DrawableRes iconRes: Int,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    Box(
        modifier = modifier
            .size(56.dp)
            .clip(CircleShape)
            .background(palette.tint),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painter = painterResource(id = iconRes),
            contentDescription = null,
            tint = palette.primary,
            modifier = Modifier.size(28.dp),
        )
    }
}

/**
 * U30 point 5 calm emergency note box on `palette.tint` ("Emergency calls still work.").
 */
@Composable
fun OsraEmergencyNoteBox(
    text: String,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    val radii = OsraTheme.LocalOsraRadii.current
    val spaces = OsraTokens.spaces
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(radii.control),
        color = palette.tint,
    ) {
        Text(
            text = text,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = spaces.lg, vertical = spaces.md),
            style = MaterialTheme.typography.bodySmall.copy(
                textDirection = TextDirection.Unspecified,
            ),
            color = palette.muted,
            textAlign = TextAlign.Center,
        )
    }
}

/**
 * U30 footer: 40 dp hairline in `palette.border`, slogan in `rowTitle` (15/20/600 `palette.ink`),
 * and plain non-clickable `osratech.com` in `secondary` (13/18 `palette.muted`).
 */
@Composable
fun OsraSloganFooter(
    slogan: String,
    domain: String,
    modifier: Modifier = Modifier,
) {
    val palette = OsraTheme.LocalOsraPalette.current
    Column(
        modifier = modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(
            modifier = Modifier
                .width(40.dp)
                .height(1.dp)
                .background(palette.border),
        )
        Spacer(modifier = Modifier.height(12.dp))
        if (slogan.isNotBlank()) {
            Text(
                text = slogan,
                style = MaterialTheme.typography.labelLarge.copy(
                    textDirection = TextDirection.Unspecified,
                ),
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
        }
        if (domain.isNotBlank()) {
            Spacer(modifier = Modifier.height(4.dp))
            Text(
                text = domain,
                style = MaterialTheme.typography.bodySmall.copy(
                    textDirection = TextDirection.Ltr,
                ),
                color = palette.muted,
                textAlign = TextAlign.Center,
            )
        }
    }
}
