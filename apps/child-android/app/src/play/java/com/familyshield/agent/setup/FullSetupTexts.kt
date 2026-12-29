package com.familyshield.agent.setup

/**
 * The store edition carries no text for what only the Full edition asks for (#2100). Every place that shows one is
 * behind the edition's own switch (`BuildConfig.CAPTURE_*`, `ChildUpdateSchedule.reportState`), so 0 is never read.
 */
internal object FullSetupTexts {
    val callSmsInvite: Int = 0
    val callSmsButton: Int = 0
    val callSmsDone: Int = 0
    val restrictedStep1: Int = 0
    val restrictedOpenAppInfo: Int = 0
    val restrictedStep2: Int = 0
    val restrictedStep3: Int = 0
    val restrictedWaiting: Int = 0
    val notificationAccessTitle: Int = 0
    val notificationAccessWhy: Int = 0
    val c05NotificationAccessTitle: Int = 0
    val c05NotificationAccessWhy: Int = 0
    val c05NotificationAccessButton: Int = 0
    val updatesTitle: Int = 0
    val updatesWhy: Int = 0
    val updatesButton: Int = 0
}
