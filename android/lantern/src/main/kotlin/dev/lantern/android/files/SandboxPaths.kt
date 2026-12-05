//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.files

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.Path

/** A folder hosts may browse: [prefix] `""` for the sandbox, `"@<name>"` for another root. */
internal data class FileRoot(val prefix: String, val folder: File)

/** A root as it is on disk right now, with every symbolic link in its path resolved. */
internal data class ResolvedRoot(val prefix: String, val path: Path)

/** A wire path turned into a real file, and the root it is inside. */
internal data class ResolvedPath(val path: Path, val root: ResolvedRoot)

/** A refusal whose message goes to the host as it is. */
internal class FilesException(message: String) : IOException(message) {
    companion object {
        fun outsideSandbox() = FilesException("That path is outside the app's sandbox.")
    }
}

/**
 * Maps the relative, `/`-separated paths of docs/protocol.md §7.5 to files and back, and is
 * the one place that guarantees nothing outside a root is ever reached — the Kotlin twin of
 * the Swift `FilesPlugin.resolve`, with the same rules:
 *
 * - `""` is the sandbox; `"@external/files/a.txt"` is inside the root named `@external`;
 * - `..` is resolved first, then symbolic links, and the result must still be inside the root;
 * - a leading `/` doesn't make a path absolute: `/etc/passwd` means `<sandbox>/etc/passwd`;
 * - a symbolic link that points nowhere is never followed, so it can't become a way out later.
 *
 * Roots are resolved on every call, not once: external storage can come and go.
 */
internal class SandboxPaths(sandbox: File, extraRoots: List<FileRoot> = emptyList()) {
    private val sandbox = FileRoot(prefix = "", folder = sandbox)
    private val extraRoots = extraRoots.sortedBy(FileRoot::prefix)

    init {
        require(extraRoots.all { it.prefix.startsWith("@") && '/' !in it.prefix }) {
            "Extra roots are named \"@<name>\": ${extraRoots.map(FileRoot::prefix)}"
        }
    }

    /**
     * The file a wire path names.
     *
     * @param followingFinalLink `false` resolves only the folders above the last component,
     *   so a symbolic link is addressed as itself — what a delete needs.
     * @throws FilesException when the path leads outside its root, or names no root.
     * @throws NoSuchFileException when a symbolic link on the way points nowhere.
     */
    fun resolve(path: String, followingFinalLink: Boolean = true): ResolvedPath {
        val (root, rest) = split(path)
        val resolvedRoot = resolve(root)
        // trimStart: a leading "/" must not turn the rest into an absolute path.
        val joined = resolvedRoot.path.resolve(rest.trimStart('/')).normalize()
        val resolved = if (followingFinalLink || joined == resolvedRoot.path) {
            joined.resolvingLinks()
        } else {
            val parent = joined.parent ?: throw FilesException.outsideSandbox()
            parent.resolvingLinks().resolve(joined.fileName)
        }
        // Path.startsWith compares whole components: /data/app is not inside /data/a.
        if (!resolved.startsWith(resolvedRoot.path)) throw FilesException.outsideSandbox()
        return ResolvedPath(resolved, resolvedRoot)
    }

    /**
     * The wire path of [path], a file inside [root]. The last component is kept as it is, so
     * a symbolic link keeps its own path instead of its target's.
     */
    fun wirePath(path: Path, root: ResolvedRoot): String {
        val relative = root.path.relativize(path).toString()
        return when {
            root.prefix.isEmpty() -> relative
            relative.isEmpty() -> root.prefix
            else -> "${root.prefix}/$relative"
        }
    }

    /** The extra roots that exist on this device right now, for the top of the sandbox's listing. */
    fun availableExtraRoots(): List<ResolvedRoot> = extraRoots.mapNotNull { root ->
        try {
            resolve(root).takeIf { Files.isDirectory(it.path) }
        } catch (_: IOException) {
            null
        }
    }

    /** The root a wire path starts in, and the rest of the path inside it. */
    private fun split(path: String): Pair<FileRoot, String> {
        if (!path.startsWith("@")) return sandbox to path
        val prefix = path.substringBefore('/')
        val root = extraRoots.firstOrNull { it.prefix == prefix } ?: throw FilesException.outsideSandbox()
        return root to path.removePrefix(prefix).trim('/')
    }

    private fun resolve(root: FileRoot): ResolvedRoot = try {
        ResolvedRoot(root.prefix, root.folder.toPath().toRealPath())
    } catch (_: NoSuchFileException) {
        val name = if (root.prefix.isEmpty()) "The app's sandbox" else "\"${root.prefix}\""
        throw FilesException("$name isn't available on this device right now.")
    }

    /**
     * The real path, with every symbolic link resolved. Unlike [Path.toRealPath] it also
     * works for a path that doesn't exist yet, by resolving the folders that do.
     */
    private fun Path.resolvingLinks(): Path = when {
        Files.exists(this) -> toRealPath()
        // A link to nothing: following it later could lead anywhere its target appears.
        Files.isSymbolicLink(this) -> throw NoSuchFileException(toString(), null, "a symbolic link to nothing")
        else -> parent?.resolvingLinks()?.resolve(fileName) ?: this
    }
}
