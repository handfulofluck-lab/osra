package com.familyshield.agent.update

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.provider.Settings
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import com.familyshield.agent.setup.SetupCompletionStore
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlertDialog

/** A phone that may not install OSRA Kids' updates (switched off by hand, or by Samsung's Auto Blocker) tells the parent. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class InstallPermissionAlertTest {
    private val waiting = BuildConfig.VERSION_CODE + 1L
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
    private val prefs = activity.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)

    private fun allowInstalls(allowed: Boolean) =
        shadowOf(activity.packageManager).setCanRequestPackageInstalls(allowed)

    private fun aBuildWaits() {
        prefs.edit().putLong("accepted_version", waiting).commit()
        FullUpdateState(activity).recordPermissionMissing(waiting)
    }

    @Test
    fun `opening OSRA Kids leads to the permission, once for each build`() {
        allowInstalls(false)
        aBuildWaits()

        val shown = ChildUpdateSchedule.showForegroundUpdate(activity, null)

        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        assertEquals(activity.getString(R.string.full_update_permission), shadowOf(dialog).message)
        val button = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
        assertEquals("the parent's text names this button", activity.getString(R.string.full_update_guide_continue), button.text)
        button.performClick()
        shadowOf(android.os.Looper.getMainLooper()).idle()
        val opened = shadowOf(activity).nextStartedActivity
        assertEquals(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, opened.action)
        assertEquals("package:${activity.packageName}", opened.dataString)

        ShadowAlertDialog.reset()
        assertEquals(shown, ChildUpdateSchedule.showForegroundUpdate(activity, shown))
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun `nothing is asked when no build waits or the permission is on`() {
        allowInstalls(false)
        assertNull(ChildUpdateSchedule.showForegroundUpdate(activity, null))
        assertFalse(FullUpdateState(activity).waitsForInstallPermission())
        aBuildWaits()
        assertTrue(FullUpdateState(activity).waitsForInstallPermission())
        prefs.edit().putLong("accepted_version", BuildConfig.VERSION_CODE.toLong()).commit()
        assertFalse("the build is installed", FullUpdateState(activity).waitsForInstallPermission())
        assertNull(ChildUpdateSchedule.showForegroundUpdate(activity, null))
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun `the parent's text speaks of notifications only when they are off`() {
        assertEquals("system_blocked", FullUpdateResultPolicy.blockedReason(noticeAvailable = true))
        assertEquals("notifications_blocked", FullUpdateResultPolicy.blockedReason(noticeAvailable = false))
    }

    // Mutants: report during setup; report for a phone whose setup belongs to an earlier pairing.
    @Test
    fun `nothing is told before setup is complete on this pairing`() {
        val told = mutableListOf<Pair<Long, String>>()
        fun permissionOff() = reportInstallPermissionOff(activity, "device-b", waiting) { _, version, reason -> told += version to reason }
        permissionOff()
        SetupCompletionStore.markCompleted(activity, "device-a")
        permissionOff()
        assertTrue(told.isEmpty())
        SetupCompletionStore.markCompleted(activity, "device-b")
        permissionOff()
        assertEquals(listOf(waiting), told.map { it.first })
    }

    @Test
    fun `the parent's alert comes before the child's notice may be skipped`() {
        val path = "src/full/java/com/familyshield/agent/update/FullUpdateWorker.kt"
        val worker = listOf(File(path), File("app/$path")).first(File::isFile).readText()
        val branch = worker.substringAfter("if (!canInstall) {").substringBefore("val updater = FullUpdater(")
        assertTrue(branch.indexOf("reportInstallPermissionOff(") in 0 until branch.indexOf("if (!store.mayShowPermissionNotice("))
    }
}
