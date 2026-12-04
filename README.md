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

**Logs**: `~/Library/Logs/Xync/xync.log`.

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
