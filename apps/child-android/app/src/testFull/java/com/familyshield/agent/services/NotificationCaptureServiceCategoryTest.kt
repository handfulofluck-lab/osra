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

    @Test
    fun `a notification of the second copy of an app is known as one from its key`() {
        // #1642. Mutants: snapshotOf leaves the profile out, or takes another field of the key.
        fun profileOf(key: String?): Int {
            val sbn = mock(StatusBarNotification::class.java)
            `when`(sbn.packageName).thenReturn("org.telegram.messenger")
            `when`(sbn.key).thenReturn(key)
            return NotificationCaptureService.snapshotOf(sbn).userId
        }
        assertEquals("first copy", 0, profileOf("0|org.telegram.messenger|7|null|10123"))
        assertEquals("Samsung's second copy", 95, profileOf("95|org.telegram.messenger|7|null|9510123"))
        assertEquals("Xiaomi's second copy", 999, profileOf("999|org.telegram.messenger|7|null|99910123"))
        assertEquals("a key nobody can read counts as the first copy", 0, profileOf("org.telegram.messenger"))
        assertEquals("no key", 0, profileOf(null))
    }
}
