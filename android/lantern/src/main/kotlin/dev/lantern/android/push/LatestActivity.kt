//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import android.app.Activity
import android.app.Application
import android.os.Bundle
import java.lang.ref.WeakReference

/**
 * The app's most recently resumed activity, until it is destroyed. Only an activity can
 * answer `shouldShowRequestPermissionRationale`, which is what tells a permission refused once
 * from one never asked for; any live activity of the app gives the same answer, so one in the
 * background will do.
 *
 * Held weakly, so the SDK never keeps a finished activity alive.
 */
internal class LatestActivity(private val application: Application) : Application.ActivityLifecycleCallbacks {
    @Volatile
    private var latest: WeakReference<Activity>? = null

    /** The activity, or `null` while the app has none (or Lantern started after it resumed). */
    val current: Activity? get() = latest?.get()

    fun start() {
        application.registerActivityLifecycleCallbacks(this)
    }

    fun stop() {
        application.unregisterActivityLifecycleCallbacks(this)
        latest = null
    }

    override fun onActivityResumed(activity: Activity) {
        latest = WeakReference(activity)
    }

    override fun onActivityDestroyed(activity: Activity) {
        if (latest?.get() === activity) latest = null
    }

    override fun onActivityPaused(activity: Activity) = Unit

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit

    override fun onActivityStarted(activity: Activity) = Unit

    override fun onActivityStopped(activity: Activity) = Unit

    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
}
