//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

@file:JvmName("LanternOkHttp")

package dev.lantern.android

import dev.lantern.android.network.okhttp.LanternInterceptor
import okhttp3.OkHttpClient

/**
 * Shows this client's calls in Lantern's network inspector, and lets hosts answer them with
 * response mocks. Retrofit and Ktor's OkHttp engine use the client they are given, so they
 * are covered the same way:
 *
 * ```kotlin
 * val client = OkHttpClient.Builder()
 *     .addInterceptor(authInterceptor)
 *     .addLantern() // last, so that it records what the interceptors before it added
 *     .build()
 *
 * val ktor = HttpClient(OkHttp) { engine { config { addLantern() } } }
 * ```
 *
 * Adding it twice (a client built from another with `newBuilder()`) adds it once. While
 * Lantern isn't running — in an app that isn't debuggable, say — the interceptor passes every
 * call through untouched. Release builds use `lantern-no-op`, where this does nothing at all.
 *
 * Only clients built this way are recorded: OkHttp has no process-wide hook, and rewriting
 * the app's bytecode to add one is more than a debugging aid should do to a build.
 */
public fun OkHttpClient.Builder.addLantern(): OkHttpClient.Builder = apply {
    if (interceptors().none { it is LanternInterceptor }) addInterceptor(LanternInterceptor(Lantern.network))
}
