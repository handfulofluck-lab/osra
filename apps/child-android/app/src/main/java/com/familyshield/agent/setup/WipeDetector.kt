package com.familyshield.agent.setup

/**
 * Issue #81: `adb shell pm clear` wipes the agent's data although device admin is active, and the wipe takes
 * the device token with it, so the phone cannot report it. What it leaves behind is recognisable: the admin
 * grant lives in the system, not in our data, so it survives; the pairing and the parent PIN do not.
 *
 * - A fresh install has no admin grant.
 * - A parent's Re-pair (behind the PIN) clears the pairing but keeps the PIN.
 * - An uninstall needs the admin removed first.
 *
 * So "admin active, not paired, no PIN" means the data was cleared. The phone says so on its next pairing
 * claim (`dataCleared`), the parent's Allow card shows it, and the Allow records a `tamper` alert.
 *
 * **#1289: setup grants admin before pairing, so that state is also a normal first install.** Setup asks for
 * device admin in step 1 and pairs in step 2, so at the pairing screen of a brand-new install all three terms
 * above are true. The fourth term records that *this install's* admin grant came from the setup flow: the
 * marker lives in the agent's own DataStore, which `pm clear` erases, so a real wipe still arrives with no
 * marker and is still flagged. A first install arrives with it and is not.
 */
object WipeDetector {
    fun dataCleared(
        adminActive: Boolean,
        paired: Boolean,
        pinConfigured: Boolean,
        setupAdminGranted: Boolean = false,
    ): Boolean = adminActive && !paired && !pinConfigured && !setupAdminGranted
}
