package com.familyshield.agent.security

import com.familyshield.agent.setup.MiuiBackgroundPopupPolicy

/**
 * What is true at the moment the strip is decided (osra-security#161). Null means the read failed.
 * Every field is a fresh read; nothing is carried over.
 */
data class StatusBarStripState(
    val enabled: Boolean,
    val manufacturer: String?,
    /** The parent's lock, pause or bedtime is on. */
    val lockActive: Boolean,
    /** LockActivity is resumed: SOS, the PIN screen, Ring, a dialer or a full-screen call pauses it. */
    val lockResumed: Boolean,
    val keyguardLocked: Boolean?,
    val sosShowing: Boolean?,
    val pinGateShowing: Boolean?,
    val alarmRinging: Boolean?,
    val callRinging: Boolean?,
    /** Android's audio mode is normal, so no call is ringing aloud or running. */
    val audioModeNormal: Boolean?,
)

/**
 * osra-security#161: when a strip may cover the status bar while Lock is in front. The reason and the ruling are on
 * the private tracker. Its effect is only known after rows on a real Xiaomi, so the switch
 * ([com.familyshield.agent.ui.theme.ChildUxFlags.xiaomiStatusBarStripEnabled]) stays off until Ahmed rules.
 *
 * Every doubt means no strip: Lock without it is what families have today, while a strip that stays over a call or
 * SOS would be a new harm.
 */
object StatusBarStripPolicy {
    /** How often the vetoes are read again while Lock is in front; a banner call does not pause LockActivity. */
    const val RECHECK_MS = 500L

    /** Taller than any known status bar, cutout included. A larger answer is not a status bar. */
    const val MAX_HEIGHT_DP = 80

    fun shouldShow(s: StatusBarStripState): Boolean =
        mayTrack(s.enabled, s.manufacturer) && s.lockActive && s.lockResumed &&
            s.keyguardLocked == false && s.sosShowing == false && s.pinGateShowing == false &&
            s.alarmRinging == false && s.callRinging == false && s.audioModeNormal == true

    /** Off, or on another make, nothing is read, drawn or scheduled. */
    fun mayTrack(enabled: Boolean, manufacturer: String?): Boolean =
        enabled && MiuiBackgroundPopupPolicy.isXiaomiFamily(manufacturer)

    /** The strip's height in pixels, or null for no strip. [insetTopPx] is Android's own status bar inset. */
    fun heightPx(insetTopPx: Int?, density: Float, inMultiWindow: Boolean): Int? {
        if (insetTopPx == null || inMultiWindow || density <= 0f) return null
        return insetTopPx.takeIf { it > 0 && it <= MAX_HEIGHT_DP * density }
    }
}
