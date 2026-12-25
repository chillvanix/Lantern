# Mocking responses

[← Lantern](../README.md)

A mock rule answers matching requests in place of the server, inside the app: the request never leaves it, and the app can't tell the difference.

1. **Network** › right-click a request › **Mock This Response…** The editor opens with the recorded status, headers and body. Or open **Mocks** in the sidebar › **+** to start from scratch.
2. Change what you need: status, headers, body (JSON is checked as you type), a delay in seconds to watch loading states.
3. **Add Rule**, then make the request again. Its row gets a **MOCK** badge and names the rule.

| | |
|---|---|
| URL pattern | `*` matches anything: `https://api.example.com/users/*`, `*/graphql`. Without a `?` in the pattern the query string is ignored, so `…/todos` also matches `…/todos?page=2`. Case-insensitive. |
| Method | Any, or one in particular. |
| Order | The first enabled rule that matches wins; drag to reorder. Untick a rule to keep it without using it; **Turn All Off** does so for all of them. |
| Scope | Rules belong to the app's bundle ID and are kept in `~/Library/Application Support/Lantern/mocks.json`, so they apply to every launch. A file Lantern can't read is set aside next to it rather than overwritten, and the Mocks tool says so. |
| Lifetime | The app uses them only while Lantern is connected. Quit Lantern (or disconnect) and it talks to the real network again. |

What a rule reaches is what Lantern intercepts: `URLSession.shared`, sessions passed to `Lantern.instrument(_:)`, and with `interceptsAllSessions` (on by default without the SDK) every session, Alamofire and Moya included. Requests reported through `LanternMonitor` / `Lantern.track(_:)` are only observed and can't be mocked. The demo's **Mock playground** makes the same request four ways (`URLSession.shared`, a custom session, Alamofire, Moya) to try this on.
