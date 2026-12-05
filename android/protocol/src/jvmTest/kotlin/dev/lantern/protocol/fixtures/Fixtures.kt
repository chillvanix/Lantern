//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.fixtures

import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.DefaultsChannel
import dev.lantern.protocol.FilesChannel
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.NetworkChannel
import dev.lantern.protocol.PushChannel
import dev.lantern.protocol.WireChannel
import java.io.File
import kotlinx.serialization.KSerializer

/**
 * The golden fixtures in Tests/Fixtures/protocol, read where they live: they are recorded
 * from the Swift models and are the single source of truth for both implementations.
 * Gradle passes their location (see protocol/build.gradle.kts).
 */
internal object Fixtures {
    val directory: File = File(
        checkNotNull(System.getProperty("lantern.fixtures")) { "Run through Gradle, which sets lantern.fixtures" },
    )

    val messages: List<FixtureFile> by lazy {
        directory.listFiles { file -> file.extension == "json" }.orEmpty().map(::FixtureFile).sortedBy { it.name }
    }

    val frames: List<File> by lazy { directory.resolve("frames").listFiles { file -> file.extension == "bin" }.orEmpty().sorted() }

    val invalidFrames: List<File> by lazy {
        directory.resolve("frames/invalid").listFiles { file -> file.extension == "bin" }.orEmpty().sorted()
    }

    fun message(name: String): FixtureFile = FixtureFile(directory.resolve("$name.json"))

    /** Every channel, so a test can find one by the plugin id in a file name. */
    val channels: List<WireChannel<*, *>> = listOf(AppChannel, DefaultsChannel, NetworkChannel, LogsChannel, FilesChannel, PushChannel)
}

/** Which side sends a message: the host (Mac or Windows app) or the device (the inspected app). */
internal enum class Direction(val wireName: String) {
    Host("host"),
    Device("device"),
}

/** One `<plugin>.<host|device>.<case>[.<variant>].json` file. */
internal class FixtureFile(val file: File) {
    val name: String = file.nameWithoutExtension
    private val parts = name.split('.')
    val plugin: String = parts[0]
    val direction: Direction = Direction.entries.single { it.wireName == parts[1] }
    val case: String = parts[2]

    val channel: WireChannel<*, *> = Fixtures.channels.single { it.id.rawValue == plugin }

    /** The serializer of the message type this file holds. */
    val serializer: KSerializer<*> = when (direction) {
        Direction.Host -> channel.hostSerializer
        Direction.Device -> channel.deviceSerializer
    }

    val text: String get() = file.readText()

    override fun toString(): String = name
}
