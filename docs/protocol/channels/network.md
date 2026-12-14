# The network channel

[← The Lantern wire protocol](../README.md)

| Direction | Message | JSON |
|---|---|---|
| host | `clear` | `{"clear":{}}` |
| host | `setMocks([MockRule])` | `{"setMocks":{"_0":[…]}}` |
| device | `history([HTTPTransaction])` | `{"history":{"_0":[…]}}` |
| device | `update([HTTPTransaction])` | `{"update":{"_0":[…]}}` |
| device | `cleared` | `{"cleared":{}}` |

- **On connect:** everything recorded so far as `history(first chunk)` followed by
  `update(next chunk)` … Chunks keep each frame far below the limit: the app estimates a
  transaction at `(request body + response body bytes) × 4 / 3 + 2048` and fills a chunk up to
  8 MiB of estimate. A host merges `history` into what it has (after a reconnect the app's
  window may be shorter than the host's).
- **`update`** carries new or changed transactions. A host upserts them by `id`. A transaction
  is typically sent twice: `pending` when it starts, then `completed` or `failed`.
- **`clear`** empties the app's record; the app answers `cleared` to every host.
- **`setMocks`** replaces *this host's* mock rules. The host sends its rules on connect and on
  every change — only to apps listing the `network.mocks` capability. The app uses the rules of
  all connected hosts, in the order the hosts connected, and drops a host's rules when it
  disconnects. The app does not reply.

**`HTTPTransaction`**

| Field | Type | | Meaning |
|---|---|---|---|
| `id` | UUID | required | |
| `startDate` | date | required | |
| `url` | string | required | Absolute URL as sent, percent-encoding intact. |
| `method` | string | required | |
| `requestHeaders`, `responseHeaders` | [`HTTPHeader`] | required | In order; names may repeat. |
| `requestBody`, `responseBody` | `HTTPBody` | optional | |
| `state` | string | required | `pending`, `completed`, `failed`. |
| `statusCode` | int | optional | |
| `errorDescription` | string | optional | Why it failed. |
| `duration` | seconds | optional | Set once finished. |
| `redirectedTo` | string | optional | On a 3xx the app followed: where the next hop went (that hop is its own transaction). |
| `mockRuleID` | UUID | optional | The rule that answered instead of the network. |

**`HTTPHeader`** `{"name","value"}`. A header the app redacts carries the value
`"<redacted by Lantern>"`.

**`HTTPBody`** `{"data","totalSize","contentType"?}`: `data` is at most the app's capture limit
(1 MiB by default); `totalSize` is the full size, so `data.length < totalSize` means truncated.

**`MockRule`** — a canned response, like Charles's Map Local:

| Field | Type | Meaning |
|---|---|---|
| `id` | UUID | |
| `isEnabled` | bool | Disabled rules never match. |
| `name` | string | For the host's list; may be empty. |
| `method` | string, optional | Absent: any method. Compared case-insensitively. |
| `urlPattern` | string | See below. |
| `statusCode` | int | |
| `headers` | [`HTTPHeader`] | |
| `body` | data | |
| `delay` | seconds | Clamped by the app to 0…60; non-finite counts as 0. |

Matching: the first enabled rule in list order whose method and pattern match. The pattern is
compared with the request URL **case-insensitively**, after trimming the pattern's whitespace
and removing the URL's `#fragment`; `*` matches any run of characters (including none), and
every other character matches itself. If the pattern contains no `?`, the URL's query string is
ignored, so `…/todos` matches `…/todos?page=2`. An empty pattern matches nothing.
