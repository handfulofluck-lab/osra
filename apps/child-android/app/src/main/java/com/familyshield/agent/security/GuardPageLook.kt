package com.familyshield.agent.security

import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Build
import android.view.Gravity
import android.view.View
import android.view.Window
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.Dp
import androidx.core.graphics.drawable.toDrawable
import androidx.core.text.BidiFormatter
import androidx.core.view.WindowCompat
import com.familyshield.agent.R
import com.familyshield.agent.ui.theme.OsraTheme
import com.familyshield.agent.ui.theme.OsraTokens

/**
 * How the parent PIN page looks, and nothing else: the design file's colours, sizes and corners on the plain
 * views of [TamperGuardActivity], light and dark with the phone. No rule of the gate lives here.
 */
internal class GuardPageLook(private val density: Float, dark: Boolean) {

    private val palette = OsraTheme.paletteFor(dark)
    private val corner = dp(OsraTheme.radiiFor(dark).control).toFloat()
    private val light = !dark

    val page: Int = palette.page.toArgb()

    private fun dp(value: Int): Int = (value * density).toInt()
    private fun dp(value: Dp): Int = dp(value.value.toInt())

    private fun TextView.type(style: OsraTokens.TypeStyle) {
        textSize = style.sizeSp.toFloat()
        typeface = if (style.weight >= BOLD_FROM) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
    }

    /** The page behind the bars too, with bar icons that can be read on it. */
    @Suppress("DEPRECATION")
    fun window(window: Window) {
        window.setBackgroundDrawable(page.toDrawable())
        window.statusBarColor = page
        window.navigationBarColor = page
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = light
        controller.isAppearanceLightNavigationBars = light
    }

    /** The mark on its tile, as on Lock (docs/design/BRAND.md §1-§2). */
    fun mark(view: ImageView) {
        val ground = GradientDrawable().apply {
            cornerRadius = dp(MARK_CORNER_DP).toFloat()
            setColor(view.context.getColor(R.color.ic_app_background))
        }
        view.background = ground
        view.setImageResource(R.drawable.ic_app_foreground)
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        view.layoutParams = LinearLayout.LayoutParams(dp(MARK_DP), dp(MARK_DP)).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            bottomMargin = dp(OsraTokens.spaces.lg)
        }
    }

    fun title(view: TextView) {
        view.type(OsraTokens.screenTitle)
        view.setTextColor(palette.ink.toArgb())
    }

    fun text(view: TextView) {
        view.type(OsraTokens.status)
        view.setTextColor(palette.muted.toArgb())
    }

    fun note(view: TextView) {
        view.type(OsraTokens.body)
        view.setTextColor(palette.muted.toArgb())
    }

    fun error(view: TextView) {
        view.type(OsraTokens.status)
        view.setTextColor(palette.danger.toArgb())
        view.setPadding(0, dp(OsraTokens.spaces.sm), 0, dp(OsraTokens.spaces.sm))
    }

    /** Call it after `inputType`, which brings the typewriter font. */
    fun field(view: EditText) {
        view.typeface = Typeface.DEFAULT
        view.setTextColor(palette.ink.toArgb())
        view.setHintTextColor(palette.muted.toArgb())
        view.background = StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_focused), box(palette.card.toArgb(), palette.primary.toArgb(), 2))
            addState(intArrayOf(), box(palette.card.toArgb(), palette.border.toArgb(), 1))
        }
        view.setPadding(dp(OsraTokens.spaces.lg), dp(OsraTokens.spaces.md), dp(OsraTokens.spaces.lg), dp(OsraTokens.spaces.md))
        view.minimumHeight = dp(OsraTokens.sizes.primaryButtonHeight)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            view.textCursorDrawable = GradientDrawable().apply {
                setColor(palette.primary.toArgb())
                setSize(dp(2), 0)
            }
        }
    }

    /** The page's main action, filled. Switched off it stays readable, and has no outline as a button to press has. */
    fun filled(button: Button) = button(
        button,
        words = ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
            intArrayOf(palette.muted.toArgb(), palette.onPrimary.toArgb()),
        ),
        ground = StateListDrawable().apply {
            addState(intArrayOf(-android.R.attr.state_enabled), box(palette.track.toArgb()))
            addState(intArrayOf(), box(palette.primary.toArgb()))
        },
    )

    fun outlined(button: Button) = button(
        button,
        words = ColorStateList.valueOf(palette.primary.toArgb()),
        ground = box(palette.raised.toArgb(), palette.border.toArgb(), 1),
    )

    private fun button(button: Button, words: ColorStateList, ground: Drawable) {
        button.type(OsraTokens.cardTitle)
        button.isAllCaps = false
        button.stateListAnimator = null
        button.setTextColor(words)
        val ripple = ColorStateList.valueOf(palette.muted.copy(alpha = RIPPLE_ALPHA).toArgb())
        button.background = RippleDrawable(ripple, ground, box(palette.ink.toArgb()))
        button.setPadding(dp(OsraTokens.spaces.lg), dp(OsraTokens.spaces.sm), dp(OsraTokens.spaces.lg), dp(OsraTokens.spaces.sm))
        button.minHeight = dp(OsraTokens.sizes.primaryButtonHeight)
        button.minimumHeight = dp(OsraTokens.sizes.primaryButtonHeight)
        button.layoutParams = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = dp(OsraTokens.spaces.md) }
    }

    private fun box(fill: Int, stroke: Int = 0, strokeDp: Int = 0): Drawable = GradientDrawable().apply {
        cornerRadius = corner
        setColor(fill)
        if (strokeDp > 0) setStroke(dp(strokeDp), stroke)
    }

    companion object {
        private const val BOLD_FROM = 600
        private const val MARK_DP = 72
        private const val MARK_CORNER_DP = 20
        private const val RIPPLE_ALPHA = 0.2f

        /** The page's colour, for the cover the service holds over a protected screen while this page closes. */
        fun pageColor(configuration: Configuration): Int = OsraTheme.paletteFor(isDark(configuration)).page.toArgb()

        fun isDark(configuration: Configuration): Boolean =
            configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES

        /** How far the page scrolls so that Continue stands above the keyboard. The PIN box never leaves the top for it. */
        fun scrollAboveKeyboard(now: Int, fieldTop: Int, buttonBottom: Int, visibleHeight: Int): Int =
            maxOf(now, minOf(buttonBottom - visibleHeight, fieldTop))

        /**
         * Android lays every password field out left to right, its hint too, so an Arabic or Urdu hint came out with
         * its words in the wrong order. This keeps the hint in its own direction; the digits stay left to right.
         */
        fun hintInOwnDirection(hint: String): String = BidiFormatter.getInstance(false).unicodeWrap(hint)
    }
}
