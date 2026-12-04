//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.files

import android.content.Context

/**
 * The app's storage as docs/protocol.md §7.5 names it: the data directory as the sandbox
 * (`files`, `cache`, `databases`, `shared_prefs`, `no_backup` and the rest are folders in it),
 * and three extra roots, each listed only while it exists:
 *
 * | Root | Folder |
 * |---|---|
 * | `@external` | `Android/data/<package>` on shared storage, the parent of `getExternalFilesDir(null)` |
 * | `@media` | `Android/media/<package>`, `externalMediaDirs[0]` |
 * | `@device-protected` | the device-protected data directory, readable before the user unlocks |
 *
 * None of them needs a permission: they all belong to the app.
 */
internal object AndroidFileRoots {
    /** Asks the system where external storage is, which may create the app's folders there: call it off the main thread. */
    fun paths(context: Context): SandboxPaths {
        val external = context.getExternalFilesDir(null)?.parentFile
        // Deprecated for new files (MediaStore is preferred), but still where an app's own media folder is.
        @Suppress("DEPRECATION")
        val media = context.externalMediaDirs.firstOrNull()
        val deviceProtected = context.createDeviceProtectedStorageContext().dataDir
        return SandboxPaths(
            sandbox = context.dataDir,
            extraRoots = listOfNotNull(
                external?.let { FileRoot("@external", it) },
                media?.let { FileRoot("@media", it) },
                FileRoot("@device-protected", deviceProtected),
            ),
        )
    }
}
