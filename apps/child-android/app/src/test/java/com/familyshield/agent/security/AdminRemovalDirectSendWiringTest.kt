package com.familyshield.agent.security

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Ahmed's 1499 fail 5: a PIN-authorized uninstall sent the parent no alert. Both admin-removal notices
 * were WorkManager-only, and the uninstall that follows within seconds drops queued work (as does a
 * stuck network constraint, osra-security#78). `onDisabled` now also sends each notice directly while
 * `goAsync()` keeps the process alive. These rows fail if either direct send is unwired.
 */
class AdminRemovalDirectSendWiringTest {

    private val receiver = sourceFile("app/src/main/java/com/familyshield/agent/security/GuardianAdminReceiver.kt")
    private val removedWorker = sourceFile("app/src/main/java/com/familyshield/agent/security/ProtectionRemovedWorker.kt")
    private val tamperWorker = sourceFile("app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt")

    private val onDisabled = receiver
        .substringAfter("override fun onDisabled(")
        .substringBefore("private fun sendNowBeforeUninstall(")
    private val sanctioned = onDisabled
        .substringAfter("AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL ->")
        .substringBefore("AdminDisabledOutcome.TAMPER_ALERT ->")
    private val tamper = onDisabled.substringAfter("AdminDisabledOutcome.TAMPER_ALERT ->")

    @Test
    fun `the PIN-authorized removal is sent directly as well as queued`() {
        assertTrue(sanctioned.contains("ProtectionRemovedWorker.enqueue("))
        assertTrue(sanctioned.contains("ProtectionRemovedWorker.dispatchNow(context, fromOnDisabled = true)"))
        assertTrue(
            "the direct send must come after the enqueue, which persists the pending record it reads",
            sanctioned.indexOf("ProtectionRemovedWorker.enqueue(") < sanctioned.indexOf("dispatchNow("),
        )
    }

    @Test
    fun `the out-of-band removal alert is sent directly as well as queued`() {
        assertTrue(tamper.contains("TamperAlertWorker.enqueue(context, TamperAlertWorker.TYPE_ADMIN_REMOVED"))
        assertTrue(tamper.contains("TamperAlertWorker.postAdminRemovedNow(context, disabledAtMs)"))
        assertTrue("TAMPER_ALERT must never notify protection-removed", !tamper.contains("ProtectionRemovedWorker"))
    }

    @Test
    fun `the direct send holds the receiver with goAsync and always finishes it inside the budget`() {
        val helper = receiver.substringAfter("private fun sendNowBeforeUninstall(").substringBefore("companion object")
        assertTrue(helper.contains("goAsync()"))
        assertTrue(helper.contains("withTimeoutOrNull(DIRECT_SEND_BUDGET_MS)"))
        assertTrue(helper.contains("finally") && helper.contains("pending?.finish()"))
        assertTrue("budget must stay under the ~10 s receiver limit", GuardianAdminReceiver.DIRECT_SEND_BUDGET_MS < 10_000L)
    }

    @Test
    fun `inside onDisabled the admin-active check cannot clear the pending record`() {
        assertTrue(removedWorker.contains("isAdminActive = { !fromOnDisabled && adminManager.isAdminActive() }"))
        assertTrue("doWork keeps the full check", removedWorker.contains("val outcome = dispatchNow(applicationContext)"))
    }

    @Test
    fun `the direct tamper post shares the worker's dedupe key and mutex`() {
        val direct = tamperWorker.substringAfter("suspend fun postAdminRemovedNow(").substringBefore("\n        }\n")
        assertTrue(direct.contains("type = TYPE_ADMIN_REMOVED"))
        assertTrue(direct.contains("adminRemovedAtMs = eventAtMs"))
        assertTrue(direct.contains("DISPATCH_MUTEX.withLock"))
        assertTrue(direct.contains("TamperAlertDispatcher("))
    }

    @Test
    fun `the App-info guard alert is sent directly as well as queued (osra-security#78 7410978228)`() {
        val service = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val unbound = sourceFile("app/src/main/java/com/familyshield/agent/security/UnboundTamperWatch.kt")
        val stepIn = service.substringAfter("private fun stepIn(").substringBefore("\n    }\n")
        assertTrue(stepIn.contains("TamperAlertWorker.enqueueAndPostGuardTriggeredImmediately("))
        assertTrue("no queue-only guard alert left", !stepIn.contains("TamperAlertWorker.enqueue("))
        assertTrue(unbound.contains("TamperAlertWorker.enqueueAndPostGuardTriggeredImmediately("))
        assertTrue(!unbound.contains("TamperAlertWorker.TYPE_GUARD_TRIGGERED,"))
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
