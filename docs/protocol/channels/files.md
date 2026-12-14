# The files channel

[← The Lantern wire protocol](../README.md)

Paths are **relative**, `/`-separated, without a leading `/`. `""` is the app's sandbox root
(`AppInfo.sandboxPath`). Further roots appear as top-level folders whose name starts with `@`:

| Root | Folder |
|---|---|
| `""` | the app's container (`NSHomeDirectory()`); a non-sandboxed Mac app's `Application Support/<bundle id>` |
| `@group.<id>` | an App Group's shared container |

A root that doesn't exist on the device is not listed.

| Direction | Message | JSON |
|---|---|---|
| host | `list(path)` | `{"list":{"path":"@group.coffee.brew/Library"}}` |
| host | `read(path)` | `{"read":{"path":"Documents/notes.txt"}}` |
| host | `readChunk(path, offset)` | `{"readChunk":{"offset":4194304,"path":"Library/Caches/intro.mp4"}}` |
| host | `delete(path)` | `{"delete":{"path":"tmp/upload.part"}}` |
| device | `listing(DirectoryListing)` | `{"listing":{"_0":{"path":"","items":[…]}}}` |
| device | `contents(FileContents)` | `{"contents":{"_0":{"path":"…","data":"…","totalSize":9437184}}}` |
| device | `chunk(FileChunk)` | `{"chunk":{"_0":{"path":"…","offset":4194304,"data":"…","totalSize":4194560}}}` |
| device | `failure(path, message)` | `{"failure":{"message":"That path is outside the app's sandbox.","path":"../../etc/passwd"}}` |

- **On connect:** `listing` of `""`. Every reply goes to the requesting host only.
- **`list`** → `listing`: directories first, then by name (localized, numeric-aware). At `""`
  the extra roots are appended as directories named and pathed `@…`.
- **`read`** → `contents` with the **first 8 MiB**, for previews.
- **`readChunk`** → `chunk` with up to **4 MiB** from `offset`. Downloads are host-paced: the
  host asks for `offset + data.length` after each chunk until `offset + data.length ≥
  totalSize` (or an empty chunk). Only one request is in flight, so a large download never
  floods the connection.
- **`delete`** removes a file or a directory with its contents, then replies `listing` of the
  parent. A symbolic link is removed itself, not its target. A root can't be deleted.
- **`failure`** answers any request that failed, with the requested path.
- `contents`, `chunk` and `failure` carry the path the host asked for, as sent, even when it
  reaches the file through a symbolic link, so the host can match a reply to its request.

**`FileItem`** `{name, path, isDirectory, size, modified?, childCount?, isSymbolicLink?}`:
`size` in bytes (64-bit), `childCount` for directories, `isSymbolicLink` only when `true` (a
link is listed as itself and never as a directory).

Every path is resolved against its root and **must stay inside it** after resolving `..` and
symbolic links; anything else is a `failure`.
