# Patchy Remote: control Patchy UI from an iPhone or iPad

Status: approved design, 2026-12-30. Branch `remote`.

## Goal

A companion app, **Patchy Remote** (iOS/iPadOS 17+), that does from a phone what a person can do in
Patchy UI's window on the Mac: see every site and its health, start, stop and restart the server,
switch PHP, share a site (every share choice the Mac offers), stop sharing, copy or send the link
and password, add a site (browsing the Mac's folders and creating new ones), change a site's
folder, remove a site, and refresh certificates. It needs pairing, and it must never give a
stranger on the network control of the Mac.

The audience is the same as Patchy UI's: people who don't use Terminal. Copy is plain language;
technical terms appear only behind Show Details.

## Decisions

**Patchy UI is the server; the phone never runs Patchy.** Every command goes through `AppModel`,
the same code path as a click in the window, so status, busy handling, password-free checks and
error explanations stay identical. Patchy's `--json` contract is untouched.

**Direct connection, not iCloud.** Kopya's phone link uses the private CloudKit database through
ApprovalKit. That isn't reused here:
- ApprovalKit requires macOS 26 and Patchy UI supports macOS 14.
- CloudKit for this Developer ID app needs an iCloud container registered in the developer portal
  (Joshua's Apple login), and round trips of 1–3 s would make folder browsing feel broken.

Instead, the same shape Apple uses in its peer-to-peer sample ("Building a custom peer-to-peer
protocol"): Bonjour on the local network, **TLS 1.2 with pre-shared keys** (Network.framework),
WebSocket framing, JSON messages. It works on the same Wi-Fi with no setup, and away from home
over Tailscale or any VPN, because the invite carries the Mac's addresses and port and the phone
tries them after Bonjour. Nothing is exposed to the internet, and there is no relay to run.

**Off by default.** Remote listens only after the person turns on *Allow Patchy Remote* in
Settings › Remote. Turning it off stops the listener and drops connections.

**Pairing needs presence at the Mac.**
1. Settings › Remote › *Pair iPhone or iPad…* shows a QR code (`RemotePairingInvite`): Mac ID and
   name, Bonjour name, addresses, port, and a fresh 32-byte secret, valid five minutes, one use.
2. The phone scans it (or pastes the code text) and connects with the secret as the TLS PSK
   (identity `pairing`). It sends `hello` with its device ID and name.
3. The Mac shows "*Device name* wants to control Patchy UI. **Pair** / **Don't Pair**". Only a click
   pairs. The Mac generates a new random 32-byte key for that device, stores it in its Keychain,
   answers `.paired(grant)`, and retires the invite.
4. The phone stores `RemotePairedMac` (with its key) in its Keychain and reconnects with
   identity = device ID, PSK = its key. A pairing connection can do nothing but pair.

Unpairing on either side deletes the key; the Mac drops the device's connections at once.

**What a phone can't do.** Anything that needs the Mac password. With password-free mode off, the
commands that change routing answer `passwordRequired`, and the phone says to set up password-free
mode on the Mac. A phone never sees or sends the Mac password. Setup, trust, Composer updates and
"Set Up Faster Images" stay Mac-only in v1.

**Files.** `listFolder` and `createFolder` are limited to the home folder (paths are standardized
and symlinks resolved before the check), hide dot-files, list folders before files, and mark a
folder that a site already uses.

## Layout

| Piece | Where | Owner |
|---|---|---|
| Contract: messages, state, pairing types | `PatchyRemoteKit/Sources/PatchyRemoteKit/RemoteProtocol.swift` | fixed (lead) |
| Transport: `RemoteServer`, `RemoteClient`, TLS-PSK, Bonjour, WebSocket | `PatchyRemoteKit/Sources/PatchyRemoteKit/` (all other files) + its tests | transport agent |
| Mac host: `RemoteHost`, state mapping, command handling, Keychain, Settings › Remote | `PatchyUI/Remote/`, small hooks in `AppModel.swift` and `SettingsView.swift`, translations | mac agent |
| iOS app | `PatchyRemote/` | ios agent |
| `project.yml`, CLAUDE.md, README | repo root | lead |

`RemoteTransport.swift` fixes the public API of the transport (signatures with empty bodies) so
the apps build against it while it's written. Don't rename or remove anything in it; adding
parameters with defaults is fine.

## Transport (PatchyRemoteKit)

- `NWListener` with TLS (PSK) + `NWProtocolWebSocket`, advertising `NWListener.Service(name:
  serviceName, type: "_patchyui._tcp")`. The port is fixed once chosen (Patchy UI stores it) so the
  invite's `port` and Tailscale addresses keep working.
- TLS 1.2 with PSK, preferring `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (forward secrecy;
  Network.framework negotiates it) with `TLS_PSK_WITH_AES_128_GCM_SHA256` as the fallback. Pairing adds
  its own X25519 exchange: the grant's key is sealed with AES-GCM under HKDF of the shared secret,
  bound to the transcript, so someone who recorded the pairing and later learns the QR code still
  can't recover the device key. At most 8 unauthenticated and 2 pairing connections at once; a
  handshake that stalls is closed hard. Each connection holds a digest of the key it proved, checked
  at hello, before every command and before every broadcast; pairing again revokes older sessions. The
  server picks the key with `sec_protocol_options_set_pre_shared_key_selection_block`: identity
  `pairing` → the current invite secret; identity = a device UUID string → that device's key;
  anything else → no key (handshake fails).
- **Bind the connection to the device.** After TLS, the first message must be `hello`, and its
  `deviceID` must be the identity whose key completed the handshake. If Network.framework doesn't
  expose which identity was used, add an application-level challenge: the server sends a nonce,
  the phone answers with HMAC-SHA256(key, nonce ‖ deviceID), the server checks it. Either way, a
  connection is never treated as device X without proof of X's key.
- `RemoteMessage` JSON per WebSocket text message. Limits: 4 MB per message, 30 s per request
  (120 s for pairing approval), at most 3 pairing attempts per invite, then it's retired.
- Server: keeps paired connections, `broadcast(state)` to all of them, `disconnect(deviceID:)`,
  reports `connectedDevicesChanged`. Handles requests concurrently but answers each by `id`.
- Client: `@Observable`, connects via Bonjour service name first, then each `hosts` entry with
  `port`; reconnects with backoff (1, 2, 5, 10 s) while connected is wanted; `send` waits for the
  matching response; `.state` messages update `state`. `pair(invite:hello:)` does the pairing flow.
- Tests (`swift test` on macOS, in-process loopback on 127.0.0.1): pairing approved and declined,
  paired command round trip, wrong key or unknown device rejected, a pairing connection can't send
  commands, broadcast reaches clients, `disconnect(deviceID:)` drops a client, an expired invite
  fails.

## Mac host (PatchyUI/Remote)

- `RemoteHost` (`@MainActor @Observable`), created by `AppModel` at launch when Remote is on.
  Implements `RemoteServerDelegate`.
- Storage: paired devices (`RemotePairedDevice`) in the login Keychain, service
  `com.87dash.PatchyUI.remote`; the Mac ID and port in UserDefaults (`RemoteMacID`, `RemotePort`);
  `RemoteEnabled` (off by default). Keys are never logged.
- State: `RemoteState` built from `AppModel` (sites in sidebar order with `SiteStatus` text and
  health, shares with link/username/password, groups, server text, PHP versions, trust, busy text,
  banner). Broadcast after every snapshot or share change, coalesced to at most one per 250 ms.
  While a device is connected, the poll runs at the fast (3 s) rate.
- Commands call AppModel's existing actions without UI: no confirmation dialogs (the phone
  confirms), no sheets. Add Site follows the Add Site sheet's logic (`AddDraft`, Total CMS install
  when asked and Composer is available), returning the same plain explanations. Busy → `.busy`;
  needs password with trust off → `.passwordRequired`; unknown site → `.notFound`.
- Settings › Remote (new tab): *Allow Patchy Remote* switch with a one-line explanation; *Pair
  iPhone or iPad…* showing the QR code (CoreImage) and a countdown; the pending pairing request
  with Pair / Don't Pair (also brought forward as an alert in the main window, so a person standing
  at the Mac sees it); paired devices with last seen and Unpair; the addresses the phone can use
  away from home (Tailscale) shown behind Show Details.
- Every new string goes into all 35 language files (see CLAUDE.md, Localization).

## iOS app (PatchyRemote)

- SwiftUI, iOS 17, iPhone and iPad. `NavigationSplitView` on iPad, stack on iPhone.
- First run: what it is, then *Pair with Patchy UI* → camera scanner (VisionKit
  `DataScannerViewController`, AVFoundation fallback) or *Paste Code*. Then "Waiting for you to click
  Pair on your Mac…", then the Mac.
- Several Macs can be paired; a list when more than one.
- Mac screen: server status line (Running · PHP 8.4) with Start / Stop / Restart and a PHP menu;
  sites grouped like the Mac's sidebar, with health marks and a link mark when shared; search.
- Site screen: status, folder, share card (link, username/password, Copy Link, Copy Address and
  Password, Share… sheet, Stop Sharing); Share menu with the same choices as the Mac's
  (`ShareCopy.choices`: the site's address open or with a password, Change Address…, a random address
  with or without a password, a trycloudflare link; without a domain, one Share button); Change
  Folder…; Remove Site (confirmation).
- Add Site: name field (".test" hint, like the Mac), folder picker that browses the Mac
  (`listFolder`) with New Folder (`createFolder`), www switch, Install Total CMS 3 switch.
- Errors are the Mac's messages. `passwordRequired` explains password-free mode is set up on the Mac.
  Connection lost shows a calm banner and reconnects.
- `-PatchyRemoteDemo YES` runs against an in-app fake Mac (made-up sites, like the Mac's demo mode),
  for layout checks and screenshots without a Mac. English only in v1.

## Preview: open a site on the phone without a tunnel

A Preview button on each site opens it in an in-app browser at its real address
(`https://northwind.test`), on the home network or over Tailscale, without sharing it to the internet.
Safari and other apps still can't open `.test` addresses; this is for checking your own work on a real
phone or iPad. Showing a client still means sharing a link.

**Mac: a preview proxy beside the Remote listener** (`PreviewProxy` in PatchyRemoteKit, run by
`RemoteServer`).
- A second `NWListener`, TLS 1.2 PSK with the same suites as Remote but no WebSocket: it speaks HTTP
  `CONNECT`. The system picks its port; `RemoteState.previewPort` tells the phone (nil from an older
  Mac, which hides Preview).
- Keys: every paired device's key, **never the invite secret**, so knowing a pairing code doesn't give
  web access. The proxy restarts with the Remote listener whenever the key set changes, and drops its
  open tunnels then, so an unpaired device loses access at once. Network.framework doesn't say which
  key a tunnel used, so access means holding the current key of some paired device (no per-device
  rights exist).
- `CONNECT host:port` is allowed only when `host` is one of Patchy's sites (or its `www.` name, when
  the site answers there) and `port` is 443 or 80. The tunnel always goes to 127.0.0.1, never to the
  name, so it can't reach anything else on the Mac or the network. Everything else gets `403`,
  malformed requests `400`. At most 32 open tunnels and an 8 KB request head; a tunnel that hasn't sent
  its request within 10 s is closed.
- Apache picks the site from the TLS SNI the phone sends, exactly as for the Mac's own browser.

**Certificates.** Patchy's sites are signed by mkcert's local CA, which the phone doesn't trust. The
Mac sends that CA's certificate (`mkcert -CAROOT`, `rootCA.pem`, the public certificate only) in answer
to `previewInfo`. The in-app browser evaluates each server trust for a site address with that
certificate as its only anchor (`SecTrustSetAnchorCertificatesOnly`); every other host keeps the
system's normal trust. Nothing is installed in iOS Settings.

**Phone: a relay, then `PreviewView`.** WebKit loads pages in its own networking process, and that
process doesn't carry a pre-shared key over to a proxy's TLS (tried first: every page failed with
-1200). So `PreviewRelay` (PatchyRemoteKit) listens on the phone's 127.0.0.1 and speaks plain HTTP
CONNECT to the browser, with a proxy password made for that browser session (other apps can reach
loopback too; anything without it gets `407`). For each tunnel it opens TLS PSK to the Mac's proxy with
this device's identity and key, forwards only the request line, and copies bytes both ways. The Mac's
address is the one the current Remote connection reached (Bonjour resolved, or the Tailscale address).
`PreviewView` is a `WKWebView` with a non-persistent data store whose `proxyConfigurations` point at
the relay, with `matchDomains` set to the site names, so fonts, CDNs and other outside services go
straight to the internet. An address bar under the title shows the page (a lock for the Mac's sites)
and takes a path (`/contact`, `index.php`), another address (`blog.test/news`) or a full http(s) URL
(`PreviewAddress`); anything else is refused in place. Back, forward, reload, Share (the page's URL),
Done. A refused or unreachable site gets a plain error with Try Again.

**App Transport Security.** After the app's own trust decision, ATS checks web content against the
system's roots again and refuses mkcert's certificates. The app sets `NSAllowsArbitraryLoadsInWebContent`
(web views only; the app's own connections keep ATS), and `PreviewView` keeps its own rule: a site name
is trusted only with mkcert's root as its anchor, every other host gets the system's normal checks.

**Tests.** PatchyRemoteKit (macOS): a `URLSession` configured like the browser reaches a stand-in for
Apache through the relay and the proxy; a host that isn't a site is refused; a wrong key, the invite
secret and a wrong relay password all fail; unpairing ends access. iOS UI tests: the demo Mac's Preview
opens the browser (no network); `testLivePreviewOpensASite` opens a real site through a Debug Patchy UI
(read-only; `PATCHY_REMOTE_PREVIEW_SITE`).

## Trial and unlock

Decided by Joshua (2026-12-30): Patchy Remote is free to download, with a 7-day free trial and a
one-time unlock of US$9.99, as in Sarcio (`~/Developer/Apps/Sarcio/docs/superpowers/specs/2026-12-29-trial-and-unlock-design.md`).

- **Products** (non-consumable, no Family Sharing): `com.87dash.PatchyRemote.trial7` ("7-Day Free
  Trial", $0) and `com.87dash.PatchyRemote.unlock` ("Unlock Patchy Remote", $9.99). The trial's
  signed purchase date starts the 7 days, so reinstalling or a second device doesn't restart it.
- **`Entitlement`** (StoreKit 2, `PatchyRemote/Entitlement.swift`): `AccessState` is `.unlocked`,
  `.trial(endsAt)`, `.expired` or `.notStarted`, from `Transaction.currentEntitlements` (verified,
  not revoked), refreshed on `Transaction.updates`.
- **The gate** (`RemoteStore.mayChange`): pairing (Pair with Patchy UI, Paste Code, Pair Another
  Mac), every command that changes something on the Mac (`RemoteStore.run`, New Folder), and
  Preview. Reading (state, logs, folder listings) keeps working after the trial, so paired Macs stay
  visible read-only. A blocked action opens the unlock sheet: Start 7-Day Free Trial (when not
  started), Unlock Patchy Remote for <price>, Restore Purchases, Not Now. The Mac screen's menu has
  Unlock Patchy Remote… (Purchases… once bought).
- **Free:** the sample Mac ("Explore with a Sample Mac" on the welcome screen), and `-PatchyRemoteDemo`.
  Debug-only test hooks: `-PatchyRemoteUnlocked YES` (live UI tests), `-PatchyRemoteShowUnlock YES`
  (the sheet as a new user sees it, for App Review's screenshot), `-PatchyRemoteIgnorePaired YES`
  (start as a fresh install). `PatchyRemote/PatchyRemote.storekit` serves both products when run
  from Xcode.

## Next: away from home without Tailscale

Most buyers won't know Tailscale. The planned second transport is an **iCloud relay**: the private
CloudKit database of the person's own Apple ID (no setup for them, no cost to us; one-time iCloud
container setup in the developer account for both bundle IDs). Each message is encrypted and
authenticated end to end with the device's paired key (AES-GCM), so iCloud only stores ciphertext.
The phone tries the direct connection first and falls back to the relay; the Mac polls the relay
only while Remote is on. Round trips are 1–2 s, so the phone shows progress on every action.

To make that a drop-in, the transport keeps request matching, timeouts, state and device
authentication in a layer over an internal channel abstraction (send/receive `RemoteMessage`
frames), with TLS-PSK + WebSocket as one implementation. Rejected: a Cloudflare tunnel to the
Mac (needs the person's own domain and puts the control port on the internet) and our own relay
server (running cost and upkeep).

## Done when

- `swift test` passes in PatchyKit and PatchyRemoteKit; the app tests pass; both apps build.
- Live: the Debug Mac app with Remote on, and the iOS app in the Simulator, pair through the QR
  text, list the real sites, share and stop sharing a throwaway site, add and remove a throwaway site
  in a new folder created from the phone, and restart the server.
