//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.files

import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlinx.coroutines.runBlocking

/**
 * The ported Swift `FilesPluginGroupTests`: Android's extra roots (`@external`, `@media`,
 * `@device-protected`) work the way App Group containers do on iOS.
 */
class FilesPluginRootsTest {
    private val base: File = Files.createTempDirectory("LanternRoots").toFile()
    private val sandbox = base.resolve("Sandbox").apply { resolve("files").mkdirs() }
    private val external = base.resolve("External").apply {
        resolve("files").mkdirs()
        resolve("files/export.json").writeText("shared")
    }
    private val paths = SandboxPaths(
        sandbox,
        listOf(FileRoot("@external", external), FileRoot("@media", base.resolve("Unmounted"))),
    )
    private val plugin = FilesPlugin(paths = { paths })

    @AfterTest
    fun removeTheFolders() {
        base.deleteRecursively()
    }

    @Test
    fun extraRootsAppearAtTheSandboxRoot() = runBlocking<Unit> {
        val top = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List(""))).listing
        val root = top.items.single { it.path == "@external" }
        assertEquals("@external", root.name)
        assertEquals(true, root.isDirectory)
        assertEquals(1, root.childCount)

        val inside = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List("@external/files"))).listing
        assertEquals(listOf("@external/files/export.json"), inside.items.map { it.path })

        val file = assertIs<FilesDeviceMessage.Contents>(plugin.handle(FilesHostMessage.Read("@external/files/export.json"))).contents
        assertEquals("shared", file.data.toByteArray().decodeToString())
        assertEquals("@external/files/export.json", file.path)
    }

    @Test
    fun aRootThatDoesntExistIsNotListed() = runBlocking<Unit> {
        val top = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.List(""))).listing

        assertEquals(listOf("@external", "files"), top.items.map { it.path })
        val failure = assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.List("@media")))
        assertEquals("\"@media\" isn't available on this device right now.", failure.message)
    }

    @Test
    fun rootPathsCannotEscape() {
        for (path in listOf("@external/..", "@external/../Sandbox", "@external/files/../../Sandbox", "@unknown/x", "@")) {
            assertFailsWith<FilesException>(path) { paths.resolve(path) }
        }
    }

    @Test
    fun aRootCantBeDeleted() = runBlocking<Unit> {
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Delete("@external")))
        assertIs<FilesDeviceMessage.Failure>(plugin.handle(FilesHostMessage.Delete("@external/")))

        assertEquals(true, external.resolve("files/export.json").exists())
    }

    @Test
    fun deletingInsideARootListsItsParentWithThePrefix() = runBlocking<Unit> {
        val listing = assertIs<FilesDeviceMessage.Listing>(plugin.handle(FilesHostMessage.Delete("@external/files/export.json"))).listing

        assertEquals("@external/files", listing.path)
        assertEquals(emptyList(), listing.items)
    }
}
