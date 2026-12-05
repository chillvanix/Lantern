//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.files

import dev.lantern.android.runtime.PeerId
import dev.lantern.android.runtime.RecordingHub
import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

/** The ported Swift `FilesPluginTests`: listing, reading and deleting inside one sandbox. */
class FilesPluginTest {
    private val root: File = Files.createTempDirectory("LanternTests").toFile().apply {
        resolve("Documents").mkdirs()
        resolve("Documents/note.txt").writeText("hello")
    }
    private val plugin = FilesPlugin(paths = { SandboxPaths(root) })

    @AfterTest
    fun removeTheSandbox() {
        root.deleteRecursively()
    }

    @Test
    fun listsDirectoriesFirst() = runBlocking<Unit> {
        root.resolve("a.txt").writeBytes(ByteArray(0))

        val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List(""))).listing

        assertEquals(listOf("Documents", "a.txt"), listing.items.map { it.name })
        assertEquals(1, listing.items.first().childCount)
        assertEquals(null, listing.items.last().childCount)
    }

    @Test
    fun ordersNamesLikeFinder() = runBlocking<Unit> {
        for (name in listOf("photo10.jpg", "Photo2.jpg", "photo1.jpg")) root.resolve(name).writeText(name)

        val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List(""))).listing

        assertEquals(listOf("Documents", "photo1.jpg", "Photo2.jpg", "photo10.jpg"), listing.items.map { it.name })
    }

    @Test
    fun describesFiles() = runBlocking<Unit> {
        val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List("Documents"))).listing

        val note = listing.items.single()
        assertEquals("note.txt", note.name)
        assertEquals("Documents/note.txt", note.path)
        assertEquals(5, note.size)
        assertEquals(false, note.isDirectory)
        assertEquals(null, note.isSymbolicLink)
        assertEquals(root.resolve("Documents/note.txt").lastModified(), note.modified?.toEpochMilliseconds())
    }

    @Test
    fun readsFilesByRelativePath() = runBlocking<Unit> {
        val contents = assertIs<FilesDeviceMessage.Contents>(plugin.handle(FilesHostMessage.Read("Documents/note.txt"))).contents

        assertEquals("hello", contents.data.toByteArray().decodeToString())
        assertEquals("Documents/note.txt", contents.path)
        assertEquals(5, contents.totalSize)
        assertEquals(false, contents.isTruncated)
    }

    @Test
    fun previewsOnlyTheFirstEightMebibytes() = runBlocking<Unit> {
        root.resolve("big.bin").writeBytes(ByteArray(9 * 1024 * 1024))

        val contents = assertIs<FilesDeviceMessage.Contents>(plugin.handle(FilesHostMessage.Read("big.bin"))).contents

        assertEquals(8 * 1024 * 1024, contents.data.size)
        assertEquals(9L * 1024 * 1024, contents.totalSize)
        assertTrue(contents.isTruncated)
    }

    @Test
    fun aFolderCantBeReadAsAFile() = runBlocking<Unit> {
        val failure = assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Read("Documents")))

        assertEquals("Documents", failure.path)
        assertEquals("\"Documents\" is a folder, not a file.", failure.message)
    }

    @Test
    fun aMissingFileIsAFailureWithItsPath() = runBlocking<Unit> {
        val failure = assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.List("Library")))

        assertEquals("Library", failure.path)
        assertEquals("There is no file or folder at \"Library\".", failure.message)
    }

    @Test
    fun refusesToEscapeTheSandbox() = runBlocking<Unit> {
        for (path in listOf("..", "../..", "Documents/../../etc", "Documents/../..")) {
            val failure = assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.List(path)), path)
            assertEquals("That path is outside the app's sandbox.", failure.message, path)
        }
    }

    @Test
    fun anAbsolutePathStaysInsideTheSandbox() {
        val resolved = SandboxPaths(root).resolve("/etc/passwd")

        assertEquals(root.toPath().toRealPath().resolve("etc/passwd"), resolved.path)
    }

    @Test
    fun deletesAndReturnsTheParentListing() = runBlocking<Unit> {
        val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.Delete("Documents/note.txt"))).listing

        assertEquals("Documents", listing.path)
        assertTrue(listing.items.isEmpty())
        assertTrue(!root.resolve("Documents/note.txt").exists())
    }

    @Test
    fun deletesAFolderWithEverythingInIt() = runBlocking<Unit> {
        root.resolve("Documents/drafts/old").mkdirs()
        root.resolve("Documents/drafts/old/a.txt").writeText("a")

        val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.Delete("Documents"))).listing

        assertEquals("", listing.path)
        assertTrue(!root.resolve("Documents").exists())
    }

    @Test
    fun theSandboxItselfCantBeDeleted() = runBlocking<Unit> {
        for (path in listOf("", "/", ".", "Documents/..")) {
            assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Delete(path)), path)
        }
        assertTrue(root.resolve("Documents/note.txt").exists())
    }

    @Test
    fun aConnectingHostGetsTheSandboxListing() = runBlocking<Unit> {
        val hub = RecordingHub()
        plugin.activate(hub)

        plugin.peerDidConnect(PeerId(7))

        val sent = hub.next()
        assertEquals(PeerId(7), sent.to)
        assertEquals("", assertIs<FilesDeviceMessage.Listing>(sent.message).listing.path)
    }
}
