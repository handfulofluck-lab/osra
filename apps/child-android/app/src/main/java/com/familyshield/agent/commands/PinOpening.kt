package com.familyshield.agent.commands

import android.content.Context
import android.os.SystemClock
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.BedtimeLockOverrideStore
import com.familyshield.agent.enforcement.BedtimeLockPolicy
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.enforcement.PinOpenStore
import com.familyshield.agent.enforcement.PinOpenTime
import com.familyshield.agent.enforcement.PinOpenTime.Stored
import com.familyshield.agent.telemetry.BootClock
import java.time.ZonedDateTime
import java.util.UUID

/**
 * osra#2248: opens the closed phone after the right parent PIN, and closes it again when the time the parent chose is up.
 * [PinOpenTime] decides, [PinOpenStore] remembers, [Phone] acts. [CommandDispatcher] owns the only instance.
 *
 * The phone never opens before the choice is stored, and the time is never forgotten before the Lock is stored again. So
 * a phone that stops in between is locked, not open.
 */
class PinOpening internal constructor(
    private val context: Context,
    private val rules: RuleRepository,
    private val phone: Phone,
    private val nowElapsedMs: () -> Long = SystemClock::elapsedRealtime,
    private val bootCount: () -> Int? = { BootClock.bootCountNow(context) },
    private val now: () -> ZonedDateTime = ZonedDateTime::now,
) {

    /** What the opening does to the phone. */
    internal interface Phone {
        /** Ends the parent's Lock, like Unlock. */
        fun endLock()

        /** [LockState] is locked again: shows it, but after SOS, a call and a ring. */
        fun showLock()

        /** Bedtime counts again or no longer, or there is a time to wait for. */
        fun checkScreens()
        fun pauseInternet()
        fun resumeInternet()

        /** Something waits for the server. */
        fun reportSoon()
    }

    /** Milliseconds until the phone locks itself again, or null when no time runs. */
    fun remainingMs(): Long? = when (val stored = PinOpenStore.stored(context)) {
        Stored.Nothing -> null
        Stored.Unreadable -> 0L
        is Stored.Running -> PinOpenTime.remainingMs(stored.opening, nowElapsedMs(), bootCount())
    }

    /** Called after the right PIN and the parent's tap. False when nothing changed because it could not be stored. */
    @Synchronized
    fun open(choice: PinOpenTime.Choice): Boolean {
        lockIfOver()
        // Locked again meanwhile, for instance by bedtime: what the first PIN ended is still to come back.
        val earlier = (PinOpenStore.stored(context) as? Stored.Running)?.opening?.ended
        val window = BedtimeLockPolicy.activeWindowId(rules.cachedRules(), now())
            ?.takeIf { it != BedtimeLockOverrideStore.suppressedWindowId(context) }
        val ended = PinOpenTime.Ended(
            lock = LockState.isActive(context) || earlier?.lock == true,
            internetPause = rules.isInternetPaused() || earlier?.internetPause == true,
            bedtimeWindow = window ?: earlier?.bedtimeWindow,
        )
        val id = UUID.randomUUID().toString()
        val at = nowElapsedMs()
        val boot = bootCount()
        val report = PinOpenStore.Report(id, at, boot, openMinutes = choice.minutes)
        if (!PinOpenStore.open(context, PinOpenTime.opening(choice, id, ended, at, boot), report)) return false
        window?.let { BedtimeLockOverrideStore.suppress(context, it) }
        phone.endLock()
        if (rules.isInternetPaused()) phone.resumeInternet()
        phone.checkScreens()
        phone.reportSoon()
        return true
    }

    /**
     * Puts back what the PIN ended once the time is up, also after a restart. Cheap while no time runs. [early]: a
     * wind-down locks the phone now. The server counts no wind-down, so it hears of the end from here.
     */
    @Synchronized
    fun lockIfOver(early: Boolean = false) {
        val stored = PinOpenStore.stored(context)
        val at = nowElapsedMs()
        val boot = bootCount()
        if (stored == Stored.Nothing || !early && !PinOpenTime.isOver(stored, at, boot)) return
        val opening = (stored as? Stored.Running)?.opening
        val endedBedtime = opening?.ended?.bedtimeWindow
        // Right after a restart the rules may not be read yet. Then the bedtime counts as running.
        val cached = rules.cachedRules()
        val activeBedtime = if (cached == null) endedBedtime else BedtimeLockPolicy.activeWindowId(cached, now())
        val back = PinOpenTime.comesBack(stored, activeBedtime)
        val wasLocked = LockState.isActive(context)
        if (back.lock && !wasLocked) LockState.set(context, LockActivity.MODE_LOCKED, durable = true)
        endBedtimePass(endedBedtime)
        PinOpenStore.finish(
            context,
            opening?.let { PinOpenStore.Report(it.id, at, boot, locked = PinOpenTime.isAnythingBack(back)) },
        )
        if (back.internetPause) phone.pauseInternet()
        if (back.lock && !wasLocked) phone.showLock()
        phone.checkScreens()
        if (opening != null) phone.reportSoon()
    }

    /** The parent's last word counts. Called before the command itself runs. */
    @Synchronized
    fun onCommand(type: String) {
        val stored = PinOpenStore.stored(context)
        if (stored == Stored.Nothing) return
        val after = PinOpenTime.afterCommand(type, stored)
        if (after.stored != stored) PinOpenStore.keep(context, after.stored)
        endBedtimePass(after.bedtimeBack)
    }

    /** Protection has ended: nothing comes back. What the server must still hear stays. */
    @Synchronized
    fun forget() {
        if (PinOpenStore.stored(context) != Stored.Nothing) PinOpenStore.keep(context, Stored.Nothing)
    }

    private fun endBedtimePass(window: String?) {
        if (window != null && window == BedtimeLockOverrideStore.suppressedWindowId(context)) BedtimeLockOverrideStore.clear(context)
    }
}
