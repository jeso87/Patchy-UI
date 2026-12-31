# Patchy Remote: App Store submission

What goes into App Store Connect for Patchy Remote 1.0 (bundle ID `com.87dash.PatchyRemote`, app ID
6854408600). Screenshots are in `docs/appstore/screenshots/` (made from the demo Mac by
`PatchyRemoteUITests/ScreenshotTests`; never real sites).

## App Information

- **Name:** Patchy Remote. **Subtitle:** Control Patchy UI on your Mac
- **Category:** Developer Tools (secondary: Utilities)
- **Privacy Policy URL:** https://eight-seven.com/apps/patchy-remote/privacy/
- **Support URL:** https://eight-seven.com/apps/patchy-remote/support/
- **Marketing URL:** https://eight-seven.com/apps/patchy-ui/#patchy-remote
- **Age rating:** answer the questionnaire with no objectionable content, and **Unrestricted Web
  Access: Yes** (Preview's address bar can open any web address). Apple sets the rating from the
  answers; with unrestricted web access it is the highest band.
- **App Privacy:** Data Not Collected.
- **Export compliance:** uses only encryption provided by Apple's operating system (TLS through
  Network.framework, CryptoKit); `ITSAppUsesNonExemptEncryption` is NO in the build.
- **Price:** Free, with in-app purchases.
- **Copyright:** 2026 Eight-Seven Inc.

## In-app purchases (non-consumable, Family Sharing off)

| Reference name | Product ID | Price | Display name | Description |
|---|---|---|---|---|
| 7-Day Free Trial | `com.87dash.PatchyRemote.trial7` | Free ($0) | 7-Day Free Trial | Use everything in Patchy Remote free for 7 days. |
| Unlock Patchy Remote | `com.87dash.PatchyRemote.unlock` | US$9.99 | Unlock Patchy Remote | Keep pairing and making changes. No subscription. |

Review screenshot for both: `docs/appstore/screenshots/iphone69-6-unlock-dark.png`. Review note for
both: "Shown when the user taps Pair with Patchy UI on the welcome screen, or from the Mac screen's
⋯ menu (Unlock Patchy Remote…). The 7-day trial is a free non-consumable, as guideline 3.1.1
describes for trials of non-subscription apps; its purchase date starts the trial."

## Description

Patchy Remote puts Patchy UI in your pocket. Patchy UI is the free Mac app for running local
websites with Patchy: friendly .test addresses, HTTPS, and PHP, without the terminal. Pair your iPhone
or iPad with it once, and everything you do on the Mac you can do from the couch.

• Start, stop and restart the web server, and switch PHP versions.
• Add a site, choosing or creating its folder by browsing your Mac, with an optional Total CMS 3 install.
• Share a site to the internet with a link, copy its address and password, and stop sharing.
• Preview any site on your iPhone or iPad at its real address, served by your Mac, without sharing it
  to the internet. Type any page into the address bar.
• See each site's errors and visits, change its folder, update Total CMS or Composer packages, and
  keep sites in groups.

Your phone talks straight to your Mac on your Wi‑Fi, or from anywhere over Tailscale or a VPN, encrypted
with a key made when you pair. Nothing goes through our servers, and the app never sees your Mac password.

Try every screen with the sample Mac. Then start a 7-day free trial, and unlock Patchy Remote once
to keep pairing and making changes. No subscription.

Requires Patchy UI on a Mac (free, from eight-seven.com) with Patchy installed.

**Promotional text:** Run your local Patchy sites from your iPhone or iPad, and preview them at their
real address without sharing them.

**Keywords:** patchy,localhost,php,apache,web server,local sites,dev server,total cms,preview,mac remote,homebrew

## App Review Information

**Sign-in required:** No.

**Notes:**

> Patchy Remote is the iPhone and iPad companion to Patchy UI, a free, open-source Mac app
> (https://github.com/jeso87/Patchy-UI, details at https://eight-seven.com/apps/patchy-ui/). It
> controls Patchy UI on the user's own Mac, directly over the local network or the user's own VPN
> (such as Tailscale). There is no account and no server of ours.
>
> **To review without a Mac:** on the welcome screen, tap **Explore with a Sample Mac**. It opens a
> made-up Mac with sites, groups, a shared site, logs and Preview, and works fully offline. Every screen
> of the app can be reached from there; Leave Sample Mac returns to the welcome screen.
>
> **In-app purchases:** pairing with a real Mac needs the free 7-day trial or the one-time unlock
> (US$9.99). Tap **Pair with Patchy UI** to see the purchase sheet with Start 7-Day Free Trial, Unlock
> Patchy Remote, and Restore Purchases. After the trial the app stays usable read-only (sites, status,
> logs); pairing, changes and Preview wait for the unlock. The sample Mac is always free.
>
> **With a real Mac (optional):** download Patchy UI with Patchy Remote support (a notarized Mac
> app, unzip and open it) from https://drop.87dash.com/cGyBW . Patchy UI needs Patchy
> (`brew install joeworkman/patchy/patchy`) to run sites. In Patchy UI open Settings › Remote, turn on Allow
> Patchy Remote, click Pair iPhone or iPad…, then on the device tap Pair with Patchy UI, scan the code,
> and click Pair on the Mac.
>
> **Permissions:** Local Network, to find and reach the user's own Mac. Camera, only to scan the pairing
> code shown on the Mac; nothing is recorded.
>
> **NSAllowsArbitraryLoadsInWebContent:** Preview shows the user's own local development sites
> (addresses like https://site.test), served by their Mac through the paired connection. Those sites
> use certificates from the user's local development certificate authority (mkcert), which no public
> CA signs. The app trusts that one certificate, which the paired Mac sends, for those site names only
> (SecTrust with it as the only anchor), and gives every other host the system's normal evaluation.
> The exception applies to web content only; the app's own connections keep full ATS.
>
> No VPN functionality: the app doesn't use NetworkExtension, creates no VPN or tunnel configuration,
> and doesn't route the device's traffic. Users may reach their Mac through a VPN they already run
> (such as Tailscale), but the app doesn't provide or configure one. Preview uses WebKit's
> per-web-view proxy setting (WKWebsiteDataStore.proxyConfigurations), pointing at a listener on the
> phone's loopback address that forwards only the user's local site names (such as site.test) to their
> paired Mac; it applies only inside that web view. The app collects no user information and shares
> nothing with us or any third party.

The no-VPN paragraph was added on 2026-12-31 after App Review's automated analysis flagged "VPN
functionality" in 1.0 (build 6), most likely from Preview's proxy configuration and the description's
mention of Tailscale. The same answer was sent as a reply in the submission's messages.

**Contact:** Joshua's name, phone and email (filled in by Joshua).

## Before submitting

1. Reviewers get the Remote-capable Mac app from https://drop.87dash.com/cGyBW (Patchy UI 1.5.1.5
   Remote preview, notarized). Keep that link working until review is done; the public release with
   Settings › Remote (merge `remote`; `scripts/release.sh`) should follow before Patchy Remote ships.
2. Create both in-app purchases above and attach them to version 1.0.
3. Upload the build (`scripts/remote-testflight.sh`), pick it for version 1.0, add screenshots, and
   submit.
