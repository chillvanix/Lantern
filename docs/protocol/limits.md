# Limits

[← The Lantern wire protocol](README.md)

| Limit | Value | Who enforces |
|---|---|---|
| Frame payload, either direction | 64 MiB (67,108,864 bytes) | receiver closes the connection |
| Frame payload, host → app | 1 MiB (1,048,576 bytes) | the app closes the connection; hosts don't send more (with ~1 KiB headroom) |
| Plugin id | 255 bytes UTF-8 | sender truncates |
| Hello timeout, app side | 3 s | app closes |
| Hello timeout, host side | 5 s | host closes |
| Frames buffered by a host before hello | 64 | host closes |
| Network history chunk | 8 MiB estimated | app |
| Recorded transactions | 1,000 and 64 MiB of bodies, oldest dropped first | app |
| Captured body per request/response | 1 MiB by default (configurable) | app; `HTTPBody.totalSize` keeps the real size |
| Log history chunk | 2 MiB estimated | app |
| Buffered log entries | 5,000 and 16 MiB of text, oldest dropped first | app |
| Depth of a nested `PlistValue` | 64 levels | app |
| File preview (`read`) | 8 MiB | app |
| File chunk (`readChunk`) | 4 MiB | app |
| Delivered notifications in `status` | 50 newest | app |
| Database search (`database.list`) | 10 folders deep, 20,000 files examined | app |
| Rows in a `database.result` | `maxRows`, at most 1,000, and about 4 MiB encoded | app; `hasMoreRows` says so |
| Text or blob in a `database.result` | 64 KiB; less with many columns (4 MiB ÷ columns ÷ 8, at least 1 KiB) | app; `totalSize` keeps the real size |
| One database statement | 5 s; 1 s without WAL | app interrupts; `failure` |
| A schema's row counts, together | 1 s; 100 ms without WAL | app leaves the rest uncounted |
| A value a statement reads or builds | 128 MiB | app; `failure` |
| Waiting for the app's database lock | 250 ms | app |
| Comparing a watched database's files (`database.watch`) | every 500 ms, only while a host watches | app |
| Requests a host keeps per session | 5,000 and 256 MB of bodies, oldest dropped first | Lantern's host; not part of the protocol |
| Mock rule delay | 0…60 s | app clamps |
| Defaults snapshot rate | one per suite per 200 ms | app coalesces |
