package com.familyshield.agent.setup

import android.content.Context
import android.os.SystemClock
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.sos.SosPendingStore
import com.familyshield.agent.telemetry.BootClock
import kotlinx.coroutines.delay

/**
 * ADR-0098: the way out for a phone whose battery setting Android greyed out.
 *
 * Android's list shows an active device administrator as unrestricted and greys it out, while the setting stays off. A
 * Play build has nothing but the list, so the setting can be given only while Device admin is off. A parent does that
 * with the parent PIN on one page with three steps ([BatteryWayOutActivity]): Device admin off, the setting on, Device
 * admin on again.
 *
 * It is not a removal of OSRA: the phone stays connected, everything else goes on, and every parent is told
 * (`battery_setting_opened`).
 */
object BatteryWayOutPolicy {

    enum class Page {
        TURN_ADMIN_OFF,
        OPEN_LIST,

        /** The list was opened and the setting is still off: try again, or turn Device admin on and do it later. */
        STILL_OFF,
        TURN_ADMIN_ON,
        DONE,
    }

    fun page(adminActive: Boolean, settingHeld: Boolean, listOpened: Boolean): Page = when {
        adminActive -> if (settingHeld) Page.DONE else Page.TURN_ADMIN_OFF
        settingHeld -> Page.TURN_ADMIN_ON
        listOpened -> Page.STILL_OFF
        else -> Page.OPEN_LIST
    }

    /** Only where Device admin is the one thing that keeps the switch away. */
    fun offered(
        settingHeld: Boolean,
        makersScreen: Boolean,
        routeNow: BatterySwitchRoute,
        routeWithoutAdmin: BatterySwitchRoute,
        deviceOwner: Boolean,
    ): Boolean = !settingHeld && !makersScreen && !deviceOwner &&
        routeNow == BatterySwitchRoute.NONE && routeWithoutAdmin == BatterySwitchRoute.LIST

    /** The PIN allows step 1 for this long, and only while the page stays open. Step 1 then opens the battery pages for as long. */
    const val PERMISSION_MS = 2 * 60_000L

    fun permitted(givenAtMs: Long?, nowMs: Long): Boolean =
        givenAtMs != null && nowMs >= givenAtMs && nowMs - givenAtMs < PERMISSION_MS

    internal const val LOOK_MS = 400L
    internal const val LOOK_AGAIN_MS = 1_000L
    internal const val WAIT_MS = 2 * 60_000L
    internal const val LEAVE_MS = 10_000L

    /** While the page is in front. A setting can go off under a page that says that it is on. */
    suspend fun lookWhilePageSaysOn(page: () -> Page, asking: () -> Boolean, lookMs: Long = LOOK_AGAIN_MS, look: () -> Unit) {
        while (true) {
            delay(lookMs)
            if (!asking() && (page() == Page.DONE || page() == Page.TURN_ADMIN_ON)) look()
        }
    }

    /**
     * While the parent is in Android's list: true as soon as the setting is on, so that the page comes back by itself.
     * Lock, a pause, Ring and SOS come first. Then, or after [waitMs], the parent comes back with the Back button.
     *
     * [comeBack] ends this wait when it works. Where a phone doesn't allow it, [endPages] still follows within
     * [LEAVE_MS]: long enough to press Back.
     */
    suspend fun comeBackByItself(
        settingHeld: () -> Boolean,
        busy: () -> Boolean,
        comeBack: () -> Unit,
        endPages: () -> Unit,
        waitMs: Long = WAIT_MS,
        leaveMs: Long = LEAVE_MS,
    ) {
        repeat((waitMs / LOOK_MS).toInt()) {
            delay(LOOK_MS)
            if (!settingHeld()) return@repeat
            if (!busy()) {
                comeBack()
                delay(leaveMs)
            }
            return endPages()
        }
        endPages()
    }

    /** Read again right before Device admin is turned off. Without a readable parent PIN there is no step 1. */
    fun mayTurnAdminOff(
        givenAtMs: Long?,
        nowMs: Long,
        offered: Boolean,
        busy: Boolean,
        pinStatus: ParentPinStatus,
    ): Boolean = permitted(givenAtMs, nowMs) && offered && !busy && pinStatus == ParentPinStatus.SET
}

/** The Android half of [BatteryWayOutPolicy]. Nothing here is cached: each call asks the phone. */
class BatteryWayOut(private val context: Context, private val deviceAdmin: DeviceAdminManager) {

    fun settingHeld(): Boolean = BatterySwitchPolicy.settingHeld(context)

    /** For saying "it is on": a phone that gives no answer isn't enough for that. */
    fun settingGiven(): Boolean = BatterySwitchPolicy.settingGiven(context)

    fun offered(): Boolean = deviceAdmin.isAdminActive() && BatteryWayOutPolicy.offered(
        settingHeld = settingHeld(),
        makersScreen = MiuiAutostartPolicy.hasBatterySaverScreen(context),
        routeNow = BatterySwitchPolicy.routeFor(context, activeDeviceAdmin = true),
        routeWithoutAdmin = BatterySwitchPolicy.routeFor(context, activeDeviceAdmin = false),
        deviceOwner = deviceAdmin.isDeviceOwner(),
    )

    /** Step 1 or 2 was left: Device admin is still off because of this page. */
    fun leftOpen(): Boolean = !deviceAdmin.isAdminActive() && isOpen(context)

    companion object {
        private const val PREFS = "battery_way_out"
        private const val KEY_OPEN = "device_admin_off"

        /** Lock, a pause, Ring and SOS come first. */
        fun busy(context: Context, internetPaused: Boolean, consentPaused: Boolean): Boolean =
            LockState.isActive(context) || internetPaused || consentPaused || Ringer.isRinging ||
                SosPendingStore.pending(context).isNotEmpty()

        /** Written to the disk before Device admin goes off, so that a restart in between can't lose it. */
        fun open(context: Context): Boolean = prefs(context).edit().putBoolean(KEY_OPEN, true).commit()

        fun isOpen(context: Context): Boolean = prefs(context).getBoolean(KEY_OPEN, false)

        /** In memory only: after a new start of the app the pages ask for the PIN again. */
        @Volatile private var pagesOpenedAtMs: Long? = null

        /**
         * The parent typed the PIN and did step 1, so Android's battery list and OSRA's own page behind it don't ask a second
         * time and don't report an attempt. Every other page of Settings asks as always.
         */
        fun pagesOpen(context: Context, nowMs: Long = SystemClock.elapsedRealtime()): Boolean =
            BatteryWayOutPolicy.permitted(pagesOpenedAtMs, nowMs) && isOpen(context)

        internal fun openPages(nowMs: Long) {
            pagesOpenedAtMs = nowMs
        }

        fun closePages() {
            pagesOpenedAtMs = null
        }

        /** The page found Device admin on, so nothing is left open. */
        fun close(context: Context) {
            closePages()
            if (!isOpen(context)) return
            prefs(context).edit().remove(KEY_OPEN).apply()
            BatteryWayOutReportWorker.cancelLater(context)
        }

        /** The receiver heard that Device admin is off or on. On ends the steps, however it was turned on. */
        fun onAdminChanged(context: Context, active: Boolean) {
            if (!isOpen(context)) return
            if (active) {
                close(context)
            } else {
                // Step 1 is done: its window opens nothing else.
                TamperState.markSanctionedRemoval(context, 0L)
            }
            BatteryWayOutReportWorker.now(context)
        }

        private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    }
}

/**
 * What the page remembers and may do. In memory only, so a new page asks for the PIN again.
 *
 * [nowMs] is the phone's running clock: changing the date doesn't make the permission longer.
 */
class BatteryWayOutSteps(
    private val context: Context,
    private val deviceAdmin: DeviceAdminManager,
    private val turnOnOnly: Boolean,
    var listOpened: Boolean,
    val busy: () -> Boolean,
    private val pinStatus: () -> ParentPinStatus,
    private val nowMs: () -> Long,
) {
    enum class AdminOff { DONE, ASK_PIN, CLOSE }

    private val wayOut = BatteryWayOut(context, deviceAdmin)
    private var pinAcceptedAtMs: Long? = null
    private var saidDone = false

    fun settingHeld(): Boolean = wayOut.settingHeld()

    /** Read from the phone. Null: the page has nothing to do here (any more) and closes. */
    fun page(): BatteryWayOutPolicy.Page? {
        val adminActive = deviceAdmin.isAdminActive()
        if (adminActive) BatteryWayOut.close(context)
        val page = BatteryWayOutPolicy.page(adminActive, wayOut.settingHeld(), listOpened)
        // The setting is given: nothing is left to do on the battery pages.
        if (page == BatteryWayOutPolicy.Page.TURN_ADMIN_ON) BatteryWayOut.closePages()
        if (page == BatteryWayOutPolicy.Page.DONE) {
            saidDone = wayOut.settingGiven()
            return page.takeIf { saidDone }
        }
        if (page != BatteryWayOutPolicy.Page.TURN_ADMIN_OFF) {
            saidDone = false
            return page
        }
        // Both were on and the battery setting went off again: that is a new round, not "do this later".
        if (saidDone) {
            saidDone = false
            listOpened = false
            return page.takeIf { wayOut.offered() && !busy() && pinStatus() == ParentPinStatus.SET }
        }
        // Device admin was turned on again without the setting: that is "do this later", not a new round.
        val later = listOpened || turnOnOnly
        return page.takeIf { !later && wayOut.offered() && !busy() && pinStatus() == ParentPinStatus.SET }
    }

    /** The PIN was accepted: every parent hears of it, also when step 1 isn't done then. */
    fun pinAccepted() {
        val now = nowMs()
        pinAcceptedAtMs = now
        TamperAlertWorker.enqueueAndPostImmediately(
            context,
            TamperAlertWorker.TYPE_BATTERY_SETTING_OPENED,
            eventAtMs = System.currentTimeMillis(),
            app = BatteryOpening(now, BootClock.bootCountNow(context) ?: -1).encode(),
        )
    }

    /** The page was left or the screen went off. */
    fun left() {
        pinAcceptedAtMs = null
    }

    fun turnAdminOff(): AdminOff {
        val now = nowMs()
        val givenAt = pinAcceptedAtMs
        if (!BatteryWayOutPolicy.permitted(givenAt, now)) return AdminOff.ASK_PIN
        pinAcceptedAtMs = null
        val allowed = BatteryWayOutPolicy.mayTurnAdminOff(givenAt, now, wayOut.offered(), busy(), pinStatus())
        if (!allowed || !BatteryWayOut.open(context)) return AdminOff.CLOSE
        BatteryWayOut.openPages(now)
        BatteryWayOutReportWorker.later(context)
        deviceAdmin.removeAdminForBatterySetting()
        return AdminOff.DONE
    }
}

/**
 * When the PIN was accepted, on the phone's running clock and with the count of its starts. The server leaves Device admin
 * out of "A permission is missing" for 10 minutes from that moment. After a restart the running clock says nothing any
 * more, so the phone then sends only the time of the event, and there is no pause.
 */
data class BatteryOpening(val elapsedMs: Long, val bootCount: Int) {

    fun encode(): String = "$elapsedMs:$bootCount"

    companion object {
        fun decode(raw: String): BatteryOpening? {
            val parts = raw.split(':')
            if (parts.size != 2) return null
            return BatteryOpening(parts[0].toLongOrNull() ?: return null, parts[1].toIntOrNull() ?: return null)
        }

        /** The two times for the alert. `openedAgoMs` starts the pause, `eventAgoMs` is only shown. */
        fun metadata(raw: String, eventAtMs: Long, nowElapsedMs: Long, nowMs: Long, nowBootCount: Int?): Map<String, String> =
            buildMap {
                val opening = decode(raw)
                if (opening != null && opening.bootCount >= 0 && opening.bootCount == nowBootCount && nowElapsedMs >= opening.elapsedMs) {
                    put("openedAgoMs", (nowElapsedMs - opening.elapsedMs).toString())
                }
                if (eventAtMs in 1..nowMs) put("eventAgoMs", (nowMs - eventAtMs).toString())
            }
    }
}
