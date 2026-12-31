package com.familyshield.agent.setup

import android.content.Context
import com.familyshield.agent.telemetry.BootClock

/**
 * Some Samsung phones keep an old device admin entry and refuse to turn device admin on until the phone is restarted.
 * A parent can then finish the setup without it. This covers device admin alone, and only when
 * - Android refused it in front of us, since the phone was last started ([noteRefused]);
 * - it was never on in this pairing ([noteAdminOn]): switched off later, it is the usual removal alert;
 * - the setup had not been completed with it before.
 *
 * It holds until the phone is started again, because a restart clears the old entry: then device admin is asked for once
 * more. The parent is told through the phone's report ([standsInPairing]), which goes on until device admin is on.
 */
object SetupWithoutAdmin {
    /** [deviceId] is null while the phone isn't paired yet; [takeOverForPairing] then hands the choice to the pairing. */
    data class State(
        val deviceId: String? = null,
        val refusedAtBoot: Int? = null,
        val chosenAtBoot: Int? = null,
        val adminWasOn: Boolean = false,
    )

    /** What is stored for another pairing doesn't count. */
    fun of(state: State, deviceId: String?): State {
        val current = deviceId?.trim()?.takeIf { it.isNotEmpty() }
        return if (state.deviceId == current) state else State(deviceId = current)
    }

    fun mayChoose(state: State, boot: Int?, setupCompleted: Boolean): Boolean =
        boot != null && state.refusedAtBoot == boot && !state.adminWasOn && (!setupCompleted || state.chosenAtBoot != null)

    fun holdsNow(state: State, boot: Int?): Boolean = boot != null && state.chosenAtBoot == boot && !state.adminWasOn

    /** Device admin is the only row this can touch. */
    fun withChoice(rows: List<OnboardingPolicy.Row>, holdsNow: Boolean): List<OnboardingPolicy.Row> = rows.map { row ->
        if (row.grant != OnboardingPolicy.Grant.DEVICE_ADMIN || row.granted) row
        else row.copy(required = row.required && !holdsNow)
    }

    fun applyTo(context: Context, rows: List<OnboardingPolicy.Row>, deviceId: String?): List<OnboardingPolicy.Row> {
        if (rows.any { it.grant == OnboardingPolicy.Grant.DEVICE_ADMIN && it.granted }) noteAdminOn(context, deviceId)
        return withChoice(rows, holdsNow(of(read(context), deviceId), BootClock.bootCountNow(context)))
    }

    /** Only the page that saw Android's refusal calls this. */
    fun noteRefused(context: Context, deviceId: String?) {
        change(context, deviceId) { it.copy(refusedAtBoot = BootClock.bootCountNow(context)) }
    }

    /** False when it isn't allowed here; then device admin stays required. */
    fun choose(context: Context, deviceId: String?, setupCompleted: Boolean): Boolean {
        val boot = BootClock.bootCountNow(context)
        return synchronized(this) {
            val state = of(read(context), deviceId)
            mayChoose(state, boot, setupCompleted) && write(context, state.copy(chosenAtBoot = boot))
        }
    }

    /** Device admin is on: the choice is forgotten, and in this pairing there is no second one. */
    fun noteAdminOn(context: Context, deviceId: String?) {
        change(context, deviceId) { State(deviceId = it.deviceId, adminWasOn = it.deviceId != null) }
    }

    /** Before a pairing is stored: a choice made in this setup goes with it, anything from an earlier pairing goes away. */
    fun takeOverForPairing(context: Context, deviceId: String, adminActive: Boolean) {
        synchronized(this) {
            val state = if (adminActive) State(adminWasOn = true) else of(read(context), null)
            write(context, state.copy(deviceId = deviceId.trim()))
        }
    }

    /** For the report: a parent chose this in the pairing, and device admin was not on since. */
    fun standsInPairing(context: Context): Boolean =
        read(context).let { it.deviceId != null && it.chosenAtBoot != null && !it.adminWasOn }

    fun clear(context: Context) {
        prefs(context).edit().clear().commit()
    }

    private fun change(context: Context, deviceId: String?, next: (State) -> State) {
        synchronized(this) {
            val stored = read(context)
            val changed = next(of(stored, deviceId))
            if (changed != stored) write(context, changed)
        }
    }

    private fun read(context: Context): State {
        val stored = prefs(context)
        fun boot(key: String) = stored.getInt(key, NO_BOOT).takeIf { it != NO_BOOT }
        return State(stored.getString(KEY_DEVICE_ID, null), boot(KEY_REFUSED), boot(KEY_CHOSEN), stored.getBoolean(KEY_ADMIN_WAS_ON, false))
    }

    private fun write(context: Context, state: State): Boolean = prefs(context).edit().clear().apply {
        state.deviceId?.let { putString(KEY_DEVICE_ID, it) }
        state.refusedAtBoot?.let { putInt(KEY_REFUSED, it) }
        state.chosenAtBoot?.let { putInt(KEY_CHOSEN, it) }
        putBoolean(KEY_ADMIN_WAS_ON, state.adminWasOn)
    }.commit()

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private const val PREFS = "osra_setup_without_admin"
    private const val KEY_DEVICE_ID = "device_id"
    private const val KEY_REFUSED = "refused_at_boot"
    private const val KEY_CHOSEN = "chosen_at_boot"
    private const val KEY_ADMIN_WAS_ON = "admin_was_on"
    private const val NO_BOOT = -1
}
