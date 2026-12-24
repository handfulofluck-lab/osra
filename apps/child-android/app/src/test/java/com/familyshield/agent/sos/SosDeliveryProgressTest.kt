package com.familyshield.agent.sos

import com.familyshield.agent.sos.SosDeliveryProgress.Status
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SosDeliveryProgressTest {
    @Test
    fun `new send is pending until the queue actually stores it or the server accepts`() {
        val progress = SosDeliveryProgress()
        assertEquals(Status.SENDING, progress.status.value)
        progress.queued()
        assertEquals(Status.QUEUED, progress.status.value)
        progress.delivered()
        assertEquals(Status.DELIVERED, progress.status.value)
    }

    @Test
    fun `late queue or failure notifications cannot undo a successful delivery`() {
        val progress = SosDeliveryProgress()
        progress.delivered()
        progress.queued()
        progress.failed()
        assertEquals(Status.DELIVERED, progress.status.value)
        assertFalse(progress.retry())
    }

    @Test
    fun `a failed delivery can be retried once while it is in flight`() {
        val progress = SosDeliveryProgress()
        progress.failed()
        assertEquals(Status.FAILED, progress.status.value)
        assertTrue(progress.retry())
        assertFalse(progress.retry())
        assertEquals(Status.SENDING, progress.status.value)
    }
}
