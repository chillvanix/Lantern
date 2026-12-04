//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.files

import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import kotlin.io.path.ExperimentalPathApi
import kotlin.io.path.deleteRecursively
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

/** The ported Swift `FilesPluginSymlinkTests`, plus links that point nowhere. */
class FilesPluginLinksTest {
    private val outsideFolder: File = Files.createTempDirectory("LanternOutside").toFile().apply {
        resolve("secret.txt").writeText("not yours")
    }
    private val root: File = Files.createTempDirectory("LanternLinks").toFile().canonicalFile.apply {
        resolve("Documents/v2").mkdirs()
        resolve("Documents/v2/data.json").writeText("keep me")
        link("current", to = resolve("Documents/v2").toPath())
        link("Documents/up", to = toPath())
        link("outside", to = outsideFolder.toPath())
        link("outside-file", to = outsideFolder.resolve("secret.txt").toPath())
        link("dangling", to = outsideFolder.resolve("not-yet").toPath())
    }
    private val plugin = FilesPlugin(paths = { SandboxPaths(root) })

    /** Path.deleteRecursively, not File's: it never follows a link, and "Documents/up" loops. */
    @OptIn(ExperimentalPathApi::class)
    @AfterTest
    fun removeTheFolders() {
        root.toPath().deleteRecursively()
        outsideFolder.toPath().deleteRecursively()
    }

    @Test
    fun deletingALinkRemovesTheLinkNotItsTarget() = runBlocking<Unit> {
        assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.Delete("current")))

        assertFalse(Files.exists(root.resolve("current").toPath(), LinkOption.NOFOLLOW_LINKS))
        assertTrue(root.resolve("Documents/v2/data.json").exists())
    }

    @Test
    fun aLinkToAnAncestorCannotWipeTheSandbox() = runBlocking<Unit> {
        assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.Delete("Documents/up")))

        assertTrue(root.resolve("Documents/v2/data.json").exists())
        assertFalse(Files.exists(root.resolve("Documents/up").toPath(), LinkOption.NOFOLLOW_LINKS))
    }

    @Test
    fun linksAreListedAsThemselves() = runBlocking<Unit> {
        val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List(""))).listing

        val current = listing.items.single { it.name == "current" }
        assertEquals("current", current.path)
        assertEquals(true, current.isSymbolicLink)
        assertEquals(false, current.isDirectory)
        assertEquals(listing.items.size, listing.items.map { it.path }.toSet().size) // unique ids
    }

    @Test
    fun aLinkInsideTheSandboxCanBeFollowed() = runBlocking<Unit> {
        val contents = assertIs<FilesDeviceMessage.Contents>(plugin.handle(FilesHostMessage.Read("current/data.json"))).contents

        assertEquals("keep me", contents.data.toByteArray().decodeToString())
        // Like the Swift SDK, the reply names the file where it really is.
        assertEquals("Documents/v2/data.json", contents.path)
    }

    @Test
    fun linksOutOfTheSandboxCannotBeFollowed() = runBlocking<Unit> {
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.List("outside")))
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Read("outside/secret.txt")))
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Read("outside-file")))
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.ReadChunk("outside-file", offset = 0)))
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Delete("outside/secret.txt")))

        assertTrue(outsideFolder.resolve("secret.txt").exists())
    }

    @Test
    fun aLinkToNothingIsNeverFollowed() = runBlocking<Unit> {
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Read("dangling")))
        // Its target appearing later must not turn it into a way out.
        outsideFolder.resolve("not-yet").writeText("arrived")
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Read("dangling")))
    }

    @Test
    fun aLinkOutCanStillBeDeletedItself() = runBlocking<Unit> {
        assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.Delete("outside")))
        assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.Delete("dangling")))

        assertTrue(outsideFolder.resolve("secret.txt").exists())
        assertFalse(Files.exists(root.resolve("outside").toPath(), LinkOption.NOFOLLOW_LINKS))
    }

    private fun File.link(name: String, to: Path) {
        Files.createSymbolicLink(resolve(name).toPath(), to)
    }
}
