package com.familyshield.agent.data

import androidx.datastore.core.DataStore
import androidx.datastore.core.okio.OkioStorage
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.PreferencesSerializer
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import java.io.File
import java.io.FileNotFoundException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import okio.FileHandle
import okio.FileSystem
import okio.ForwardingFileSystem
import okio.Path
import okio.Path.Companion.toOkioPath
import okio.Source
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #741: on a fresh install the settings file does not exist until the first write renames it into
 * place. A read that finds no file just before that rename, and then sees the file, must return the settings.
 * DataStore before 1.1.3 rethrows `FileNotFoundException` there, which crashed the app at its first start.
 *
 * The tests use the DataStore version the app ships with, and the same storage as `AgentSettings`.
 */
class SettingsFirstWriteRace741Test {
    private val dir: File = Files.createTempDirectory("settings-741").toFile()
    private val path: Path = File(dir, "settings.preferences_pb").toOkioPath()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @After
    fun tearDown() {
        scope.cancel()
        dir.deleteRecursively()
    }

    /** Mutant: `datastore-preferences:1.1.1` in app/build.gradle.kts -> the read throws FileNotFoundException. */
    @Test
    fun `a read that overlaps the first write returns the settings`() = runBlocking {
        val files = FirstWriteOverlap(path)
        val store = open(files)
        assertNull("fresh install: nothing stored yet", store.data.first()[KEY])

        files.onFirstWrite = {
            scope.async { store.data.first() }.also { read ->
                read.invokeOnCompletion { files.readMissedOrEnded.countDown() }
            }
        }
        store.edit { it[KEY] = "stored" }

        assertTrue("the read must have found no file before the first write finished", files.missed)
        assertEquals("stored", files.overlappingRead!!.await()[KEY])
    }

    /** Mutant: a storage that reports a missing file as an error -> a fresh install cannot start. */
    @Test
    fun `a missing file still reads as empty settings`() = runBlocking {
        assertTrue(open(FileSystem.SYSTEM).data.first().asMap().isEmpty())
    }

    private fun open(files: FileSystem): DataStore<Preferences> = PreferenceDataStoreFactory.create(
        storage = OkioStorage(files, PreferencesSerializer) { path },
        scope = scope,
    )

    /**
     * Real files, with one read held at the point that matters: it starts while the first write is under way,
     * finds no file, and learns so only after the rename.
     */
    private class FirstWriteOverlap(private val settings: Path) : ForwardingFileSystem(FileSystem.SYSTEM) {
        var onFirstWrite: (() -> Deferred<Preferences>)? = null
        @Volatile var overlappingRead: Deferred<Preferences>? = null
        @Volatile var missed = false
        val readMissedOrEnded = CountDownLatch(1)
        private val renamed = CountDownLatch(1)
        @Volatile private var writeUnderWay = false

        override fun openReadWrite(file: Path, mustCreate: Boolean, mustExist: Boolean): FileHandle {
            onFirstWrite?.let { startRead ->
                onFirstWrite = null
                writeUnderWay = true
                overlappingRead = startRead()
                check(readMissedOrEnded.await(10, TimeUnit.SECONDS)) { "the read never reached the file" }
            }
            return super.openReadWrite(file, mustCreate, mustExist)
        }

        override fun source(file: Path): Source = try {
            super.source(file)
        } catch (e: FileNotFoundException) {
            // The write reads the file too, but before openReadWrite; a miss after that is the other read's.
            if (file == settings && writeUnderWay) {
                missed = true
                readMissedOrEnded.countDown()
                check(renamed.await(10, TimeUnit.SECONDS)) { "the first write never finished" }
            }
            throw e
        }

        override fun atomicMove(source: Path, target: Path) {
            super.atomicMove(source, target)
            if (target == settings) renamed.countDown()
        }
    }

    private companion object {
        val KEY = stringPreferencesKey("device_id")
    }
}
