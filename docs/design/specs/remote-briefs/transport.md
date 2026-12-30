# Transport agent: PatchyRemoteKit

Read `common.md` beside this file first.

**You own:** everything under `PatchyRemoteKit/` except `Sources/PatchyRemoteKit/RemoteProtocol.swift` (the contract, fixed). You implement the bodies in `RemoteTransport.swift` (keep its public signatures; you may add parameters with defaults, and add internal types and new files).

**Do:** the "Transport" section of the spec. Network.framework `NWListener`/`NWConnection`, TLS 1.2 PSK (`sec_protocol_options_add_pre_shared_key`, `sec_protocol_options_set_pre_shared_key_selection_block`, PSK ciphersuite), WebSocket (`NWProtocolWebSocket`), Bonjour advertise (server) and resolve by service name (client), then direct hosts. Bind each connection to the device cryptographically (see spec). Pairing flow end to end. Reconnect/backoff, timeouts, size limits, invite retirement after 3 attempts.

**Tests:** in-process loopback tests on 127.0.0.1 covering every bullet in the spec's Transport tests list. `cd PatchyRemoteKit && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`. The package must also build for iOS: `DEVELOPER_DIR=... xcodebuild -scheme PatchyRemoteKit -destination 'generic/platform=iOS Simulator' -derivedDataPath build-kit build` from `PatchyRemoteKit/`.

**Derived data:** `build-kit` (inside PatchyRemoteKit) for xcodebuild.

Report to the lead when the tests pass, with the test list.
