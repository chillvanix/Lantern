//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host.agent

import dev.lantern.host.Adb
import java.io.IOException
import kotlin.time.Duration.Companion.minutes

/** Why the agent can't run in an app, in words a person can act on. */
public class AgentException(message: String) : IOException(message)

/**
 * Starts Lantern in apps built without it, through Lantern's agent: the Android counterpart
 * of the Mac app's "Inspect a Simulator App…" (docs/android-no-sdk.md). Once the agent is in,
 * the app listens like an app with the SDK, and hosts find it the usual way (docs/protocol.md
 * §2.3).
 *
 * Every call blocks while adb runs: call them off the UI thread. Failures a person can fix
 * (an app that isn't debuggable, a device too old) are [AgentException]s; adb's own failures
 * are other [IOException]s.
 */
public class AgentLauncher(private val adb: Adb, bundle: AgentBundle) {
    private val installer = AgentInstaller(adb, bundle)
    private val abis = bundle.abis

    /**
     * The apps on [serial] the agent can run in, sorted: the ones the user installed (not the
     * system's) that are debuggable — for which `run-as`, which installing the agent needs,
     * works. One device-side loop rather than one adb call per app.
     */
    public fun debuggableApps(serial: String): List<String> =
        adb.shell(serial, LIST_DEBUGGABLE_APPS).lineSequence().map(String::trim).filter(String::isNotEmpty).sorted().toList()

    /**
     * Installs the agent in [packageName] and starts the app again with it, so that it is in
     * place before `Application.onCreate`: the way to see the app from its first request. The
     * app's launcher activity is started, as tapping its icon would.
     *
     * @throws AgentException when the agent can't run in the app, or the app can't be started.
     */
    public fun relaunch(serial: String, packageName: String) {
        val abi = checkTarget(serial, packageName)
        val activity = launcherActivity(serial, packageName)
        val agent = installer.install(serial, packageName, abi)
        val output = adb.shell(serial, "am start -S -W --attach-agent-bind '${agent.attachArgument}' -n '$activity'", timeout = 1.minutes)
        output.lineSequence().firstOrNull { it.startsWith("Error") }?.let { error ->
            throw AgentException("Android couldn't start $packageName: ${error.removePrefix("Error:").trim()}")
        }
    }

    /**
     * Installs the agent in [packageName]'s running process. Lantern starts at once; OkHttp
     * clients the app built before are not recorded, which is why [relaunch] is the default.
     * Attaching to an app that already runs the agent changes nothing.
     *
     * @throws AgentException when the agent can't run in the app, or the app isn't running.
     */
    public fun attach(serial: String, packageName: String) {
        val abi = checkTarget(serial, packageName)
        if (adb.shell(serial, "pidof $packageName || true").isBlank()) {
            throw AgentException("$packageName isn't running. Relaunch it with Lantern instead, or start it first.")
        }
        val agent = installer.install(serial, packageName, abi)
        adb.shell(serial, "am attach-agent $packageName '${agent.attachArgument}'")
    }

    /**
     * Checks everything the agent needs before anything is copied or restarted — `am` itself
     * says nothing when it can't attach an agent to an app that isn't debuggable: it starts
     * the app without one. Returns the ABI the app's processes run as.
     */
    private fun checkTarget(serial: String, packageName: String): String {
        require(PACKAGE_NAME.matches(packageName)) { "\"$packageName\" isn't a package name" }
        val apiLevel = adb.shell(serial, "getprop ro.build.version.sdk").trim().toIntOrNull()
        if (apiLevel == null || apiLevel < MINIMUM_API_LEVEL) {
            throw AgentException("$serial runs Android API ${apiLevel ?: "?"}; Lantern's agent needs Android 10 (API $MINIMUM_API_LEVEL) or newer.")
        }
        val facts = PackageFacts.parse(adb.shell(serial, "dumpsys package $packageName"), packageName)
            ?: throw AgentException("$packageName isn't installed on $serial.")
        if (!facts.isDebuggable) {
            throw AgentException(
                "$packageName isn't debuggable. Lantern runs only in debuggable builds, such as a debug build type; " +
                    "install one, or add the Lantern SDK to it.",
            )
        }
        val abi = facts.primaryAbi ?: adb.shell(serial, "getprop ro.product.cpu.abi").trim()
        if (abi !in abis) throw AgentException("$packageName runs as $abi, and the agent bundle has no agent for it (only ${abis.sorted().joinToString()}).")
        return abi
    }

    /** The activity the app's icon starts, as `package/class`. */
    private fun launcherActivity(serial: String, packageName: String): String =
        adb.shell(serial, "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER $packageName")
            .lineSequence().map(String::trim).lastOrNull { it.startsWith("$packageName/") }
            ?: throw AgentException("$packageName has no launcher activity to start. Start it yourself, then attach Lantern to it.")

    public companion object {
        /** Android 10, the first with `am start --attach-agent-bind`. */
        public const val MINIMUM_API_LEVEL: Int = 29

        /** Package names go into shell commands, so only what Android allows in one gets in. */
        private val PACKAGE_NAME = Regex("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+")

        private const val LIST_DEBUGGABLE_APPS =
            "for p in \$(pm list packages -3 | cut -d: -f2); do run-as \$p true 2>/dev/null && echo \$p; done; true"
    }
}
