//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.files

import dev.lantern.protocol.FileChunk
import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

/** The ported Swift `FilesPluginChunkTests`: downloads paced by the host, 4 MiB at a time. */
class FilesPluginChunkTest {
    private val root: File = Files.createTempDirectory("LanternChunks").toFile()
    private val plugin = FilesPlugin(paths = { SandboxPaths(root) })

    @AfterTest
    fun removeTheSandbox() {
        root.deleteRecursively()
    }

    @Test
    fun downloadsAFileLargerThanThePreviewLimitInChunks() = runBlocking<Unit> {
        val original = ByteArray(10 * 1024 * 1024) { index -> (index * 31).toByte() }
        root.resolve("big.sqlite").writeBytes(original)

        val assembled = ByteArrayOutputStream()
        var offset = 0L
        var requests = 0
        while (true) {
            val chunk = assertIs<FilesDeviceMessage.Chunk>(plugin.handle(FilesHostMessage.ReadChunk("big.sqlite", offset))).chunk
            requests += 1
            assertTrue(chunk.data.size <= FileChunk.MAXIMUM_SIZE)
            assembled.write(chunk.data.toByteArray())
            offset += chunk.data.size
            if (chunk.isLast) break
        }

        assertContentEquals(original, assembled.toByteArray()) // all 10 MiB, not the 8 MiB preview cap
        assertEquals(3, requests)
    }

    @Test
    fun aChunkPastTheEndIsEmptyAndLast() = runBlocking<Unit> {
        root.resolve("small.txt").writeText("tiny")

        val chunk = assertIs<FilesDeviceMessage.Chunk>(plugin.handle(FilesHostMessage.ReadChunk("small.txt", offset = 100))).chunk

        assertEquals(0, chunk.data.size)
        assertEquals(100, chunk.offset)
        assertTrue(chunk.isLast)
    }
}
