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
| Buffered log entries | 5,000, oldest dropped first | app |
| File preview (`read`) | 8 MiB | app |
| File chunk (`readChunk`) | 4 MiB | app |
| Delivered notifications in `status` | 50 newest | app |
| Mock rule delay | 0…60 s | app clamps |
| Defaults snapshot rate | one per suite per 200 ms | app coalesces |
