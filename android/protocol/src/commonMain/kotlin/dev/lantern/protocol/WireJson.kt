//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import kotlinx.serialization.json.Json

/**
 * The JSON rules every message body follows (docs/protocol.md §4), as a configured [Json].
 *
 * - An optional field that is `null` is left out, as Swift encodes `nil`; a field that is
 *   absent or `null` decodes as `null`.
 * - Keys a peer doesn't know are ignored, so a newer peer's optional fields don't break
 *   an older one.
 * - Fields with default values are still written: on the wire, only `null` is omitted.
 *
 * Dates, binary data, UUIDs and non-finite decimals have serializers of their own,
 * attached to the model fields that hold them.
 */
public val WireJson: Json = Json {
    explicitNulls = false
    encodeDefaults = true
    ignoreUnknownKeys = true
}
