//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import dev.lantern.protocol.coding.MessageSerializer
import dev.lantern.protocol.coding.WireDataSerializer
import dev.lantern.protocol.coding.WireDateSerializer
import dev.lantern.protocol.coding.messageCase
import kotlin.time.Instant
import kotlinx.io.bytestring.ByteString
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * The app's files (docs/protocol.md §7.5). Paths are relative and `/`-separated; `""` is
 * the sandbox root. Other roots are top-level folders whose name starts with `@`: an App
 * Group (`@group.<id>`) on Apple platforms; `@external`, `@media` and `@device-protected`
 * on Android.
 */
public object FilesChannel : WireChannel<FilesHostMessage, FilesDeviceMessage>(
    PluginId.Files,
    FilesHostMessage.serializer(),
    FilesDeviceMessage.serializer(),
)

@Serializable(with = FilesHostMessageSerializer::class)
public sealed interface FilesHostMessage {
    @Serializable
    public data class List(public val path: String) : FilesHostMessage

    /** The first [FileContents.MAXIMUM_PREVIEW_SIZE] bytes, for previews. */
    @Serializable
    public data class Read(public val path: String) : FilesHostMessage

    /** One piece of a download, paced by the host: one request in flight at a time. */
    @Serializable
    public data class ReadChunk(public val path: String, public val offset: Long) : FilesHostMessage

    /** A file, or a directory with its contents; answered with the parent's listing. */
    @Serializable
    public data class Delete(public val path: String) : FilesHostMessage
}

@Serializable(with = FilesDeviceMessageSerializer::class)
public sealed interface FilesDeviceMessage {
    @Serializable
    public data class Listing(@SerialName("_0") public val listing: DirectoryListing) : FilesDeviceMessage

    @Serializable
    public data class Contents(@SerialName("_0") public val contents: FileContents) : FilesDeviceMessage

    @Serializable
    public data class Chunk(@SerialName("_0") public val chunk: FileChunk) : FilesDeviceMessage

    /** Any request that failed, with the path it asked for. */
    @Serializable
    public data class Failure(public val path: String, public val message: String) : FilesDeviceMessage
}

internal object FilesHostMessageSerializer : MessageSerializer<FilesHostMessage>(
    "FilesHostMessage",
    listOf(
        messageCase("list", FilesHostMessage.List.serializer()),
        messageCase("read", FilesHostMessage.Read.serializer()),
        messageCase("readChunk", FilesHostMessage.ReadChunk.serializer()),
        messageCase("delete", FilesHostMessage.Delete.serializer()),
    ),
)

internal object FilesDeviceMessageSerializer : MessageSerializer<FilesDeviceMessage>(
    "FilesDeviceMessage",
    listOf(
        messageCase("listing", FilesDeviceMessage.Listing.serializer()),
        messageCase("contents", FilesDeviceMessage.Contents.serializer()),
        messageCase("chunk", FilesDeviceMessage.Chunk.serializer()),
        messageCase("failure", FilesDeviceMessage.Failure.serializer()),
    ),
)

/** Directories first, then by name. */
@Serializable
public data class DirectoryListing(public val path: String, public val items: List<FileItem>)

@Serializable
public data class FileItem(
    public val name: String,
    public val path: String,
    public val isDirectory: Boolean,
    /** Bytes. */
    public val size: Long,
    @Serializable(with = WireDateSerializer::class) public val modified: Instant? = null,
    /** Entries in a directory. */
    public val childCount: Int? = null,
    /** Only ever `true`: a link is listed as itself, never as the directory it points to. */
    public val isSymbolicLink: Boolean? = null,
)

@Serializable
public data class FileContents(
    public val path: String,
    @Serializable(with = WireDataSerializer::class) public val data: ByteString,
    public val totalSize: Long,
) {
    public val isTruncated: Boolean get() = data.size < totalSize

    public companion object {
        public const val MAXIMUM_PREVIEW_SIZE: Int = 8 * 1024 * 1024
    }
}

@Serializable
public data class FileChunk(
    public val path: String,
    public val offset: Long,
    @Serializable(with = WireDataSerializer::class) public val data: ByteString,
    public val totalSize: Long,
) {
    public val isLast: Boolean get() = offset + data.size >= totalSize

    public companion object {
        public const val MAXIMUM_SIZE: Int = 4 * 1024 * 1024
    }
}
