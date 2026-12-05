//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.files

import android.content.Context
import android.system.Os
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import org.junit.runner.RunWith

/** The files inspector on a real app's storage: its folders, its extra roots, and links out of it. */
@RunWith(AndroidJUnit4::class)
class AndroidFilesTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val plugin = FilesPlugin(paths = { AndroidFileRoots.paths(context) })
    private val folder = File(context.filesDir, "lantern-files-test-${System.nanoTime()}").apply { mkdirs() }

    @AfterTest
    fun removeTheFolder() {
        folder.listFiles()?.forEach { it.delete() } // Links are deleted as links.
        folder.delete()
    }

    @Test
    fun theSandboxIsTheDataDirectoryWithTheExtraRootsOnTop() = runBlocking<Unit> {
        context.cacheDir.mkdirs()
        context.getExternalFilesDir(null)

        val top = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List(""))).listing
        val paths = top.items.map { it.path }

        assertContains(paths, "files")
        assertContains(paths, "cache")
        assertContains(paths, "@external")
        assertContains(paths, "@device-protected")
        for (root in top.items.filter { it.path.startsWith("@") }) assertTrue(root.isDirectory, root.path)
    }

    @Test
    fun readsAndDeletesAFileInFiles() = runBlocking<Unit> {
        File(folder, "note.txt").writeText("hello")
        val path = "files/${folder.name}/note.txt"

        val contents = assertIs<FilesDeviceMessage.Contents>(plugin.handle(FilesHostMessage.Read(path))).contents
        assertEquals("hello", contents.data.toByteArray().decodeToString())
        assertEquals(path, contents.path)

        val parent = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.Delete(path))).listing
        assertEquals("files/${folder.name}", parent.path)
        assertEquals(emptyList(), parent.items)
    }

    @Test
    fun externalStorageIsItsOwnRoot() = runBlocking<Unit> {
        val external = checkNotNull(context.getExternalFilesDir(null))
        val export = File(external, "lantern-export-${System.nanoTime()}.json").apply { writeText("{}") }
        try {
            val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List("@external/files"))).listing
            assertContains(listing.items.map { it.path }, "@external/files/${export.name}")
        } finally {
            export.delete()
        }
    }

    @Test
    fun aLinkOutOfTheSandboxIsListedButNeverFollowed() = runBlocking<Unit> {
        Os.symlink("/system/etc", File(folder, "system").path)
        val path = "files/${folder.name}/system"

        val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List("files/${folder.name}"))).listing
        assertEquals(true, listing.items.single().isSymbolicLink)

        val failure = assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.List(path)))
        assertEquals("That path is outside the app's sandbox.", failure.message)
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Read("$path/hosts")))
    }

    @Test
    fun traversalOutOfTheSandboxIsRefused() = runBlocking<Unit> {
        for (path in listOf("..", "files/../..", "@external/..", "@device-protected/../..")) {
            val failure = assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.List(path)), path)
            assertEquals("That path is outside the app's sandbox.", failure.message, path)
        }
    }
}
