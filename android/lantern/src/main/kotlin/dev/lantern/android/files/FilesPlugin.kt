//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.files

import dev.lantern.android.runtime.DevicePlugin
import dev.lantern.android.runtime.Hub
import dev.lantern.android.runtime.PeerId
import dev.lantern.android.support.NaturalOrder
import dev.lantern.protocol.DirectoryListing
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.FileChunk
import dev.lantern.protocol.FileContents
import dev.lantern.protocol.FileItem
import dev.lantern.protocol.FilesChannel
import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import dev.lantern.protocol.PluginId
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.AccessDeniedException
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.NotDirectoryException
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.BasicFileAttributes
import kotlin.time.Instant
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.io.bytestring.ByteString
import kotlinx.io.bytestring.unsafe.UnsafeByteStringApi
import kotlinx.io.bytestring.unsafe.UnsafeByteStringOperations
import kotlinx.serialization.SerializationException

/**
 * Browses the app's files (docs/protocol.md §7.5): the data directory, and the extra roots
 * (`@external`, `@media`, `@device-protected`) as folders at its top. The Kotlin twin of the
 * Swift SDK's `FilesPlugin`, with the same limits — an 8 MiB preview, 4 MiB chunks paced by
 * the host — and the same containment: every path goes through [SandboxPaths].
 *
 * Every reply goes to the host that asked, and all file work runs on [dispatcher].
 *
 * @param paths where the roots are. Called once, on first use and off the main thread:
 *   finding external storage asks the system, and may create the app's folder there.
 */
internal class FilesPlugin(
    paths: () -> SandboxPaths,
    private val dispatcher: CoroutineDispatcher = Dispatchers.IO,
) : DevicePlugin {
    override val id: PluginId = PluginId.Files

    private val paths by lazy(paths)

    @Volatile private var hub: Hub? = null

    override suspend fun activate(hub: Hub) {
        this.hub = hub
    }

    override suspend fun deactivate() {
        hub = null
    }

    override suspend fun peerDidConnect(peer: PeerId) {
        reply(FilesHostMessage.List(path = ""), to = peer)
    }

    override suspend fun receive(envelope: Envelope, from: PeerId) {
        val message = try {
            FilesChannel.decodeHost(envelope)
        } catch (_: SerializationException) {
            return // From a newer host, perhaps; nothing this SDK can answer.
        }
        reply(message, to = from)
    }

    private suspend fun reply(message: FilesHostMessage, to: PeerId) {
        hub?.send(FilesChannel, handle(message), to)
    }

    /** The answer to one request; every failure becomes a `failure` with the requested path. */
    suspend fun handle(message: FilesHostMessage): FilesDeviceMessage = withContext(dispatcher) {
        try {
            when (message) {
                is FilesHostMessage.List -> FilesDeviceMessage.Listing(list(message.path))
                is FilesHostMessage.Read -> FilesDeviceMessage.Contents(read(message.path))
                is FilesHostMessage.ReadChunk -> FilesDeviceMessage.Chunk(readChunk(message.path, message.offset))
                is FilesHostMessage.Delete -> FilesDeviceMessage.Listing(delete(message.path))
            }
        } catch (error: IOException) {
            val path = message.requestedPath
            FilesDeviceMessage.Failure(path, describe(error, path))
        }
    }

    // MARK: - Requests

    private fun list(path: String): DirectoryListing {
        val (directory, root) = paths.resolve(path)
        val items = Files.newDirectoryStream(directory).use { children ->
            children.mapNotNull { child ->
                try {
                    item(child, root)
                } catch (_: IOException) {
                    null // Deleted between listing the folder and reading the entry.
                }
            }
        }.toMutableList()
        if (path.isEmpty()) {
            // The extra roots show up as folders at the top of the sandbox.
            items += paths.availableExtraRoots().map(::rootItem)
        }
        val byName = NaturalOrder()
        items.sortWith(compareBy<FileItem> { !it.isDirectory }.thenBy(byName, FileItem::name))
        return DirectoryListing(path, items)
    }

    private fun read(path: String): FileContents {
        val (file, root) = paths.resolve(path)
        return open(file, path) { channel ->
            val data = channel.readUpTo(FileContents.MAXIMUM_PREVIEW_SIZE, from = 0)
            FileContents(paths.wirePath(file, root), data, totalSize = maxOf(channel.size(), data.size.toLong()))
        }
    }

    private fun readChunk(path: String, offset: Long): FileChunk {
        val (file, root) = paths.resolve(path)
        return open(file, path) { channel ->
            val data = channel.readUpTo(FileChunk.MAXIMUM_SIZE, from = maxOf(offset, 0))
            FileChunk(paths.wirePath(file, root), offset, data, totalSize = maxOf(channel.size(), offset + data.size))
        }
    }

    /** Deletes a file, or a folder with everything in it, and returns the parent's listing. */
    private fun delete(path: String): DirectoryListing {
        // Not following the last link: deleting a link removes the link, never its target.
        val (target, root) = paths.resolve(path, followingFinalLink = false)
        if (target == root.path) throw FilesException.outsideSandbox()
        deleteRecursively(target)
        return list(parent(path))
    }

    // MARK: - File system

    private fun item(child: Path, root: ResolvedRoot): FileItem {
        // NOFOLLOW_LINKS: a link is described as itself, and never as the folder it points to.
        val attributes = Files.readAttributes(child, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        val isDirectory = attributes.isDirectory
        return FileItem(
            name = child.fileName.toString(),
            path = paths.wirePath(child, root),
            isDirectory = isDirectory,
            size = if (attributes.isRegularFile) attributes.size() else 0,
            modified = Instant.fromEpochMilliseconds(attributes.lastModifiedTime().toMillis()),
            childCount = if (isDirectory) childCount(child) else null,
            isSymbolicLink = if (attributes.isSymbolicLink) true else null,
        )
    }

    private fun rootItem(root: ResolvedRoot): FileItem = FileItem(
        name = root.prefix,
        path = root.prefix,
        isDirectory = true,
        size = 0,
        modified = Instant.fromEpochMilliseconds(Files.getLastModifiedTime(root.path).toMillis()),
        childCount = childCount(root.path),
    )

    /** `null` for a folder the app may not list (rare inside its own storage). */
    private fun childCount(directory: Path): Int? = try {
        Files.newDirectoryStream(directory).use { children -> children.count() }
    } catch (_: IOException) {
        null
    }

    private fun <T> open(file: Path, path: String, read: (FileChannel) -> T): T {
        if (Files.isDirectory(file)) throw FilesException("\"$path\" is a folder, not a file.")
        return FileChannel.open(file, StandardOpenOption.READ).use(read)
    }

    /**
     * Up to [limit] bytes from [from] on. The buffer is sized by what the file holds, so a
     * small file never costs a 4 or 8 MiB allocation.
     */
    @OptIn(UnsafeByteStringApi::class)
    private fun FileChannel.readUpTo(limit: Int, from: Long): ByteString {
        val available = (size() - from).coerceIn(0, limit.toLong()).toInt()
        val buffer = ByteBuffer.allocate(available)
        var position = from
        while (buffer.hasRemaining()) {
            val count = read(buffer, position)
            if (count < 0) break // The file shrank while being read.
            position += count
        }
        val bytes = if (buffer.hasRemaining()) buffer.array().copyOf(buffer.position()) else buffer.array()
        // The array is never touched again, so wrapping it saves copying up to 8 MiB.
        return UnsafeByteStringOperations.wrapUnsafe(bytes)
    }

    /** Deletes [target] and, for a folder, everything in it, without following any link. */
    private fun deleteRecursively(target: Path) {
        Files.walkFileTree(
            target,
            object : SimpleFileVisitor<Path>() {
                override fun visitFile(file: Path, attributes: BasicFileAttributes): FileVisitResult {
                    Files.delete(file)
                    return FileVisitResult.CONTINUE
                }

                override fun postVisitDirectory(directory: Path, error: IOException?): FileVisitResult {
                    if (error != null) throw error
                    Files.delete(directory)
                    return FileVisitResult.CONTINUE
                }
            },
        )
    }

    private fun parent(path: String): String = path.split('/').filter(String::isNotEmpty).dropLast(1).joinToString("/")

    /** A message for people: what went wrong with the path they asked for. */
    private fun describe(error: IOException, path: String): String = when (error) {
        is FilesException -> error.message.orEmpty()
        is NoSuchFileException -> "There is no file or folder at \"$path\"."
        is NotDirectoryException -> "\"$path\" is a file, not a folder."
        is AccessDeniedException -> "The app isn't allowed to open \"$path\"."
        else -> error.message ?: "\"$path\" couldn't be read."
    }

    private val FilesHostMessage.requestedPath: String
        get() = when (this) {
            is FilesHostMessage.List -> path
            is FilesHostMessage.Read -> path
            is FilesHostMessage.ReadChunk -> path
            is FilesHostMessage.Delete -> path
        }
}
