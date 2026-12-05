# Releasing Lantern for Mac

Lantern is distributed outside the Mac App Store (it talks to `usbmuxd` and runs
`simctl`, which the App Store sandbox forbids): a notarized DMG on GitHub Releases,
plus a Homebrew cask.

## One-time setup

1. **Developer ID certificate.** Xcode → Settings → Accounts → (your team) → Manage
   Certificates → **+** → *Developer ID Application*. Only the Account Holder can do this.
2. **Notarization key.** App Store Connect → Users and Access → Integrations →
   App Store Connect API → Team Keys → **+**, role *Developer*. Download
   `AuthKey_XXXXXXXXXX.p8` (only once) and note the **Key ID** and **Issuer ID**.
3. **Local notary profile** (for releasing from your Mac):
   ```bash
   xcrun notarytool store-credentials lantern-notary \
     --key ~/Downloads/AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer <issuer-uuid>
   ```
4. **GitHub secrets** (for releasing from CI) — repository → Settings → Secrets → Actions:

   | Secret | Value |
   |---|---|
   | `DEVELOPER_ID_P12` | `base64 -i DeveloperID.p12 \| pbcopy` — Keychain Access → export the certificate *with* its key |
   | `DEVELOPER_ID_P12_PASSWORD` | the export password |
   | `NOTARY_API_KEY` | contents of `AuthKey_XXXXXXXXXX.p8` |
   | `NOTARY_KEY_ID` | Key ID |
   | `NOTARY_ISSUER_ID` | Issuer ID |
   | `TAP_TOKEN` | fine-grained token with *Contents: write* on `chillvanix/homebrew-tap` (optional) |

## Release

```bash
git tag v0.2.0 && git push origin v0.2.0     # CI builds, signs, notarizes, publishes
```

or locally:

```bash
SIGN=1 NOTARY_PROFILE=lantern-notary Scripts/release.sh 0.2.0
```

A release build carries Lantern's agent for Android apps without the SDK, which Gradle builds
from `android/` (`Scripts/build-android-agent.sh`), so the Mac that builds it needs JDK 21 and the
Android SDK (`ANDROID_HOME`, or Android Studio's default location). The release fails without them
rather than ship a Lantern that can't start the agent.

Without signing secrets the workflow still publishes, with an unsigned DMG.

## Install (for users)

```bash
brew install --cask chillvanix/tap/lantern
```
or download the DMG from Releases and drag Lantern to Applications.
