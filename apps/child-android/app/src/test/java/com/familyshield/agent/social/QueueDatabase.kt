package com.familyshield.agent.social

import androidx.room.Room
import com.familyshield.agent.data.db.FamilyShieldDatabase
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.robolectric.RuntimeEnvironment

/**
 * A real database file for [SocialScanQueue] tests that close it and open it again, as a restart of the app does.
 *
 * Room waits for ever when it is closed while a query is just opening it, and a cancelled query still runs to its end.
 * So [close] ends the queues first, then waits for the queries that run, and only then closes the file.
 */
class QueueDatabase(private val name: String) {
    private lateinit var queries: ExecutorService
    private val queues = mutableListOf<SocialScanQueue>()

    var db: FamilyShieldDatabase = open()
        private set

    private fun open(): FamilyShieldDatabase {
        queries = Executors.newFixedThreadPool(4)
        return Room.databaseBuilder(RuntimeEnvironment.getApplication(), FamilyShieldDatabase::class.java, name)
            .allowMainThreadQueries().setQueryExecutor(queries).build()
    }

    fun uses(queue: SocialScanQueue) {
        queues += queue
    }

    private fun close() {
        runBlocking { queues.forEach { it.shutDown() } }
        queues.clear()
        queries.shutdown()
        assertTrue("a query is still running", queries.awaitTermination(30, TimeUnit.SECONDS))
        db.close()
    }

    fun reopen() {
        close()
        db = open()
    }

    fun delete() {
        close()
        RuntimeEnvironment.getApplication().deleteDatabase(name)
    }
}
