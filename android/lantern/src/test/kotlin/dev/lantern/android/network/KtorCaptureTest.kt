//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

/**
 * Ktor's OkHttp engine: Lantern comes in through the engine's OkHttp configuration, and a
 * coroutine cancelled by the app cancels the OkHttp call that Lantern watches.
 */
class KtorCaptureTest : HttpStackContract() {
    override val stack: KtorStack = KtorStack(capture)
}
