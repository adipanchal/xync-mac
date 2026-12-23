# Xync for Mac

The macOS app of Xync: your Android phone on your Mac. It shows notifications, messages, calls,
photos and files, and mirrors the phone's screen, over your local Wi-Fi with end-to-end encryption.

The phone app lives in **[xync-android](https://github.com/adipanchal/xync-android)**. Both apps
speak the same wire protocol, described in [`protocol/`](protocol/).

| Folder | What |
|---|---|
| `Xync/` | SwiftUI menu bar app |
| `XyncCore/` | Connection, crypto, protocol and features (no UI) |
| `XyncCoreTests/` | Unit tests plus interop tests against the Python reference phone |
| `XyncShare/` | Share extension |
| `protocol/` | **The contract.** `PROTOCOL.md` (source of truth), `schema.json`, `fixtures/`, `vectors/` |
| `tools/` | Python reference implementation, `fakepeer.py`, vector generator, consistency checks |

## Build & run

Xcode 26+: open `Xync.xcodeproj`, choose the **Xync** scheme and press Run. The app lives in the
menu bar (no Dock icon). From the command line:

```sh
xcodebuild -project Xync.xcodeproj -scheme Xync -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Xync.app
```

`project.yml` is the XcodeGen source; run `xcodegen` only after editing it.

First launch:
* **Local Network**: click *Allow* (or System Settings → Privacy & Security → Local Network → Xync).
  Without it the phone sees the Mac but can't connect.
* **Keychain**: the app is signed "to run locally", so after a rebuild macOS may ask to let Xync
  read its key; click *Always Allow*. To stop that, pick your (free) Personal Team under
  Signing & Capabilities.

**Tests**: `scripts/test.sh` (protocol checks, Python reference, Mac XCTest).
With xync-android checked out next to this repo, `scripts/test-all.sh` runs both apps' tests.

**Debug builds log to** `~/Library/Logs/Xync/xync.log`.

## Trial and license

Xync is open source (GPL-3.0, see [LICENSE](LICENSE)). **A copy you build from source is free**:
no trial, no key; Settings shows "Built from Source". It doesn't update itself (Sparkle is off, or it
would replace it with the official build): to update, pull the latest source and build again.

The official download (built by `scripts/release.sh`, which compiles with
`XYNC_OFFICIAL`) is free for 14 days from its first launch, then needs a lifetime license key from
[Dodo Payments](https://dodopayments.com). The Android app is free. Without a trial or a license
the Mac turns the phone away with `error {code:"unlicensed"}` (PROTOCOL.md §4.13) and shows
"Your free trial has ended"; the phone stays paired and comes back once a key is entered.

- **Code**: `XyncCore/License/` (status, Keychain storage, Dodo client, `LicenseManager`),
  `Xync/UI/LicenseViews.swift` (locked screen, Activate sheet), the License section in Settings.
- **Live checkout**: `LicenseConfig.liveProductId` controls both the release app's **Buy Xync**
  link and the product allowed during activation. Keep it in sync with `xync-web/src/config.ts`.
  The app goes directly to Dodo's checkout. Buyers can paste the emailed key in Settings.
  Website purchases return to the site's `?thanks` dialog.
- **Dodo product**: one lifetime license with automatic keys, two Mac activations, and no expiry.
  Verify that the live checkout opens before distributing the official build.
- **Checks**: a key is activated once (`/licenses/activate`, named after the Mac), re-checked daily
  (`/licenses/validate`), and keeps working offline for 30 days. A refund or a disabled
  key locks it at the next check. Deactivate in Settings frees the activation.
- Xync stores the license in the protected value of the login Keychain item
  `com.theadidev.xync.mac.license`. After verifying the saved value, it clears legacy copies
  in preferences and Keychain attributes. macOS may request Keychain access after an update.
  If the Keychain is unavailable, unlock it, allow Xync access and click **Try Again**.
- **Testing the trial in a debug build**: `defaults write com.theadidev.xync.mac XyncOfficialBuild -bool YES`
  makes it behave like the official build (`defaults delete … XyncOfficialBuild` undoes it).
- **Test checkout**: run `npm run dev` in `xync-web` and launch the debug app with the
  argument `-XyncOfficialBuild YES` for that run. **Buy Xync** opens [local pricing](http://localhost:5173/#pricing).
  Select **Test checkout**, simulate a successful payment, then use **Activate in Xync** or paste
  the key into Settings. Debug builds use a separate Keychain item and accept only Xync's
  `LicenseConfig.testProductIds` on Dodo's test server. Release builds ignore test licenses.
- **Debug trial**: `defaults write com.theadidev.xync.mac XyncTrialOffsetDays -int 15`
  pretends 15 days have passed (not saved); `defaults delete … XyncTrialOffsetDays` undoes it.
  `open "xync://activate?key=…"` opens the Activate sheet with the key filled in.

## Releasing

Xync is sold from the website, not the Mac App Store. Releases are universal builds (Apple
silicon + Intel). Installed copies update themselves through [Sparkle](https://sparkle-project.org).

**Signing.** Set `XYNC_TEAM_ID` to the expected Apple team ID and install the matching
Developer ID Application certificate. Configure notarization once with
`xcrun notarytool store-credentials xync-notary --apple-id <apple id> --team-id <team id> --password <app-specific password>`.
The release script verifies the exported app and the app mounted from the final installer.
Use `scripts/make-dmg.sh` for a local ad hoc test build only.

**Sparkle key.** The signing key is in the login Keychain (account `xync`). Its public half is
`SUPublicEDKey` in `project.yml`. **Back up the private key**: without it, installed copies can
never be updated again.
`build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account xync -x xync-sparkle-key.txt`
Keep that file somewhere safe, such as a password manager, never in the repo. To restore it, run
the same tool with `-f`.

**Each release**

1. In `project.yml`, raise `CFBundleShortVersionString` and `CFBundleVersion` for Xync and
   XyncShare. Sparkle compares `CFBundleVersion`, so it must go up every time. Then run `xcodegen`.
2. Optional: put release notes in `release-notes/<version>.html`.
3. Run `scripts/release.sh`. It runs the test suite, then builds and notarizes the app and installer.
   It checks the version, download address, size and Sparkle signature in `build/release/appcast.xml`
   against the exported app and `build/release/Xync-<version>.dmg`. Only use the outputs if the script succeeds.
   Test installation and upgrade on a separate Mac, including Keychain access, activation and reconnecting a paired phone.
4. On GitHub, create release `v<version>` on adipanchal/xync-mac, attach **both** files, and keep
   it marked "latest". Installed apps read
   `https://github.com/adipanchal/xync-mac/releases/latest/download/appcast.xml`.

Build with `-destination 'generic/platform=macOS'`, as `make-dmg.sh` does. Without it,
`xcodebuild` builds only for this Mac's chip. Debug builds never check for updates. The hardened
runtime stays off in `project.yml`, because it won't load XyncCore.framework from an
ad-hoc-signed app. Only the notarized path in `release.sh` turns it on.

## Changing the protocol

`protocol/` and `tools/` exist in both repos. **This repo holds the master copy.**

1. Edit `protocol/PROTOCOL.md` **and** `protocol/schema.json` here.
2. Add or update fixtures in `protocol/fixtures/`. If crypto or framing changed, update
   `tools/xyncproto.py` and run `tools/.venv/bin/python tools/gen_vectors.py`.
3. Run `tools/run_tests.sh`.
4. Run `scripts/sync-shared.sh` to copy `protocol/` and `tools/` into `../xync-android`.
5. Update **both** apps and commit both repos. Their unit tests read the same fixtures and vectors;
   `scripts/check-shared.sh` (part of each repo's tests) fails if the two copies differ.

## Testing without a phone

See [tools/README.md](tools/README.md): `fakepeer.py --as phone` stands in for the Android app.

## Working on both apps

Keep both repos side by side:

```
xync/
├── xync-mac/        https://github.com/adipanchal/xync-mac
└── xync-android/    https://github.com/adipanchal/xync-android
```

## License

[GPL-3.0](LICENSE). You may build, change and share Xync; copies you share must stay open source
under the same license.
