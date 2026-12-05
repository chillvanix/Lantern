//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

@file:JvmName("LanternOkHttp")

package dev.lantern.android

import okhttp3.OkHttpClient

/** The release-build twin of the SDK's `addLantern()`: the client is left as it is. */
public fun OkHttpClient.Builder.addLantern(): OkHttpClient.Builder = this
