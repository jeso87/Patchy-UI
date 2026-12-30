# Mac agent: Patchy UI's Remote host

Read `common.md` beside this file first.

**You own:** `PatchyUI/Remote/` (new files welcome), and the minimal hooks you need in `PatchyUI/AppModel.swift`, `PatchyUI/Views/SettingsView.swift` and the main window for the pairing alert, plus `PatchyUI/Localizable.xcstrings` and `translations/*.json` for your new strings. Also tests for your logic in `PatchyUITests/` (new file, e.g. `RemoteHostTests.swift`).

**Do:** the "Mac host" section of the spec: `RemoteHost` implementing `RemoteServerDelegate`; Keychain store for paired devices; UserDefaults keys; building `RemoteState` from AppModel; mapping every `RemoteCommand` to AppModel actions without UI, with the right `RemoteFailure` codes; folder listing/creation limited to the home folder; broadcast coalescing; fast polling while a device is connected; Settings › Remote tab (switch off by default, Pair iPhone or iPad… with QR code via CoreImage `CIQRCodeGenerator` from `RemotePairingInvite.encoded` and a 5-minute countdown, pending request with Pair / Don't Pair also as an alert in the main window, paired list with last seen and Unpair, away-from-home addresses behind Show Details). Keep AppModel's single `runTask` path.

The transport bodies are being written at the same time by another agent; build against the signatures in `RemoteTransport.swift`. Put pure logic (state mapping, path checks, command validation) where the tests can reach it without a network.

**Localization:** after any UI text, build, `python3 scripts/sync-catalog.py --prune`, add each new key to all 35 `translations/*.json` preserving each file's key order (load and dump with `json.dumps(d, ensure_ascii=False, indent=2) + "\n"`, no sort_keys), `python3 scripts/merge-translations.py`, then `--check`. Arabic/Hebrew/Persian strings that start with a placeholder start with U+200F.

**Checks:** `xcodebuild test -project "Patchy UI.xcodeproj" -scheme "Patchy UI" -destination 'platform=macOS' -derivedDataPath build-mac` and a Debug build with `-derivedDataPath build-mac`. Check the Settings tab visually with the Debug build in demo mode (`-PatchyDebugDemo YES -ApplePersistenceIgnoreState YES`; screencapture the window). Demo mode must not start the listener unless you add a debug flag for it (e.g. `-PatchyDebugRemote YES`), and Debug builds must never touch the installed app's Keychain items or defaults in a way that breaks it: use a distinct Keychain service suffix and defaults keys in DEBUG.

**Derived data:** `build-mac`.
