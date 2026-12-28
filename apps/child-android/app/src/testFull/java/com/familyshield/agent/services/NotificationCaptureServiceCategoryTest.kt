package com.familyshield.agent.services

import android.app.Notification
import android.service.notification.StatusBarNotification
import org.junit.Assert.assertEquals
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`

class NotificationCaptureServiceCategoryTest {
    @Test
    fun `notification adapter maps the platform category into the capture policy`() {
        // Mutant: omitting category from snapshotOf makes WhatsApp non-message filtering unreachable on device.
        val notification = mock(Notification::class.java).apply { category = Notification.CATEGORY_STATUS }
        val sbn = mock(StatusBarNotification::class.java)
        `when`(sbn.notification).thenReturn(notification)
        `when`(sbn.packageName).thenReturn("com.whatsapp")
        `when`(sbn.key).thenReturn("0|com.whatsapp|1|null|10123")
        val snapshot = NotificationCaptureService.snapshotOf(sbn)
        assertEquals(Notification.CATEGORY_STATUS, snapshot.category)
    }
}
