package com.familyshield.agent.security

/**
 * Dedicated parent-PIN gate for [com.familyshield.agent.commands.RingActivity].
 *
 * Stays in the application's task with the ring screen (so Home cannot leave an active alarm in a
 * hidden task, #734), while keeping its own manifest entry separate from [TamperGuardActivity] so
 * tapping Stop on a ring never re-enters an earlier in-task PIN gate opened for another screen.
 */
class TamperGuardRingActivity : TamperGuardActivity()
