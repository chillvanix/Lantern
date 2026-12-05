//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.agent

import kotlin.test.Test
import kotlin.test.assertEquals
import okhttp3.Interceptor
import okhttp3.OkHttpClient

/** What the agent does to a builder the app is about to build a client from, with the real OkHttp. */
class OkHttpHookTest {
    private val appInterceptor = Interceptor { chain -> chain.proceed(chain.request()) }

    @Test
    fun lanternGoesAfterTheAppsOwnInterceptors() {
        val builder = OkHttpClient.Builder().addInterceptor(appInterceptor)

        OkHttpHook.prepare(builder)

        assertEquals(listOf(appInterceptor.javaClass.name, LANTERN_INTERCEPTOR), builder.build().interceptors.map { it.javaClass.name })
    }

    @Test
    fun aClientMadeFromAnotherKeepsItsOneInterceptor() {
        val first = OkHttpClient.Builder().also(OkHttpHook::prepare).build()

        // newBuilder() copies the interceptors; the constructor's hook then sees Lantern's already.
        val second = first.newBuilder().also(OkHttpHook::prepare).build()

        assertEquals(1, second.interceptors.count { it.javaClass.name == LANTERN_INTERCEPTOR })
    }

    @Test
    fun anythingButABuilderIsLeftAlone() {
        OkHttpHook.prepare("not a builder")
        OkHttpHook.prepare(Any())
    }

    private companion object {
        const val LANTERN_INTERCEPTOR = "dev.lantern.android.network.okhttp.LanternInterceptor"
    }
}
