package com.familyshield.agent.update

import android.content.Context
import androidx.work.WorkerParameters
import java.nio.file.Files
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Test
import org.mockito.Mockito

class FullUpdateWorkerReportTest {

    @Test
    fun `a missing manifest is a failure not a verified up to date result`() {
        val server = MockWebServer()
        server.start()
        val root = Files.createTempDirectory("osra-worker-report-test").toFile()
        try {
            server.enqueue(MockResponse().setResponseCode(404))
            val context = Mockito.mock(Context::class.java)
            val preferences = FakePreferences()
            Mockito.`when`(context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)).thenReturn(preferences)
            Mockito.`when`(context.filesDir).thenReturn(root)
            val worker = FullUpdateWorker(context, Mockito.mock(WorkerParameters::class.java))
            val endpoints = FullUpdateEndpoints.stagingAsset(
                server.url("/child.apk").toString(),
                server.hostName,
            )

            val outcome = worker.checkAndUpdate(FullUpdateConfig(endpoints, emptyMap(), "test"))

            assertEquals("failed", outcome.result)
            assertEquals("bad_manifest", outcome.failureCode)
        } finally {
            server.shutdown()
            root.deleteRecursively()
        }
    }
}
