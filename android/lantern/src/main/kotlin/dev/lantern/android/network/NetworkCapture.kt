//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

/**
 * What every HTTP hook shares: where requests are recorded, which mocks answer them, and
 * whether Lantern runs at all.
 *
 * One instance lives as long as the process (the `Lantern` object owns it), because hooks
 * live in the app's HTTP clients, which outlive any start and stop of Lantern. While Lantern
 * isn't running, a hook steps aside entirely: the request goes out untouched, unrecorded and
 * unmocked — which is also all that happens in an app that isn't debuggable.
 *
 * @param isRunning read on every request, so recording starts and stops at the moment
 *   `Lantern.start` and `Lantern.stop` return, like the Swift SDK's.
 */
internal class NetworkCapture(
    val recorder: NetworkRecorder,
    val mocks: ResponseMocks,
    private val isRunning: () -> Boolean,
) {
    val isRecording: Boolean get() = isRunning()
}
