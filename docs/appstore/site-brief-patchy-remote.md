# Brief for the eight-seven.com agent: Patchy Remote pages for App Store submission

You're the agent for eight-seven.com. Joshua asked for the pages below so Patchy Remote can be
submitted to the App Store: App Store Connect needs a **Privacy Policy URL** and a **Support URL**,
and a **Marketing URL** is optional. Follow the site's own conventions: Vibracart Pro Dashboard's
`privacy.php` and `support.php` (in `src/apps/vibracart-pro-dashboard/`) are the model, and the
existing Patchy UI page (`src/apps/patchy-ui.php`) is where Patchy Remote belongs. Use the site's
normal way of publishing, and report back when the pages are live.

Do not start sub-agents. When done or stuck, report with:
`hc send t1j "SITE DONE: <privacy URL> | <support URL> | <marketing URL> | <notes>"`

## The app

- **Name on the App Store:** Patchy Remote. **Home screen name:** Patchy. iPhone and iPad, iOS 17 or later.
  Free. Bundle ID `com.87dash.PatchyRemote`. Publisher: Eight-Seven Inc.
- **What it is:** the iPhone and iPad companion to **Patchy UI**, the free, open-source (MIT) Mac app
  for running local websites with Patchy (Joe Workman's Homebrew tool). Patchy UI is downloaded from
  GitHub (https://github.com/jeso87/Patchy-UI/releases), not the Mac App Store.
- **What you can do from the phone**, once it's paired with Patchy UI on your Mac:
  - Start, stop and restart the web server, and switch PHP versions.
  - Add a site, choosing or creating its folder by browsing the Mac, with an optional Total CMS 3 install.
  - Share a site to the internet (Patchy's Cloudflare tunnel), copy its link and password, stop sharing.
  - **Preview** any site on the phone at its real address (`https://yoursite.test`), served by the
    Mac, with no tunnel and nothing shared to the internet. An address bar opens any page.
  - Errors and Visits logs, Change Folder, Update Total CMS / Composer packages, Set Up Faster
    Images, sidebar groups, Refresh Certificates, Remove Site.
- **How it connects:** directly to the Mac on the same Wi-Fi network (found with Bonjour), or from
  anywhere over Tailscale or a VPN. Nothing goes through Eight-Seven's servers or any cloud.
- **Pairing:** in Patchy UI on the Mac, Settings › Remote › turn on Remote › Pair iPhone or iPad…,
  then scan the code on the Mac with the phone (or paste it) and click Pair on the Mac. Remote is off
  on the Mac until turned on.
- **Try it without a Mac:** the welcome screen has "Explore with a Sample Mac", which shows made-up
  sites and sends nothing anywhere.

## Privacy facts (for the policy)

- **Collects nothing.** No account, no analytics, no ads, no tracking, no crash-reporting SDK, no
  third-party SDKs. Eight-Seven receives no data from the app. App Store label: Data Not Collected.
- **Talks only to your own Mac**, directly, encrypted (TLS with a key made for that phone when it
  pairs). The key is kept in the phone's Keychain and in the Mac's Keychain; Forget This Mac on the
  phone, or Unpair on the Mac, deletes it.
- **What the Mac sends the phone:** what Patchy UI's window shows: site names, folders on the Mac,
  server status, share links and their passwords, recent log lines, and folder names when browsing
  the Mac's home folder. It stays on the phone only while the app shows it; nothing is uploaded anywhere.
- **Camera:** used only to scan the pairing code shown on the Mac. No photos or video are saved or sent.
- **Local network permission:** needed to find and reach the Mac.
- **Preview:** pages from your Mac's sites come from the Mac; anything those pages load from the
  internet (fonts, scripts, images) is fetched by the phone directly, as in any browser. Preview keeps
  no history, cookies or cache after it's closed.
- **Apple:** if the user shares crash reports or TestFlight feedback with developers through Apple,
  Apple's own policies cover that.
- Children: not directed at children. Contact: the site's usual contact route.

## Support page facts

- Requirements: an iPhone or iPad with iOS 17+, a Mac with Patchy UI (with Patchy Remote support; the
  Remote-capable release is the next Patchy UI release) and Patchy installed, Remote turned on in
  Patchy UI's Settings.
- Can't find the Mac: same Wi-Fi; Patchy UI open with Remote on; allow Local Network for Patchy
  (iOS Settings › Privacy & Security › Local Network); a firewall on the Mac (for example Little Snitch)
  may need to allow Patchy UI. Away from home: Tailscale on both, addresses shown in Patchy UI's
  Settings › Remote › Show Details.
- "Your password is needed on the Mac": some changes need password-free mode, which is set up once
  in Patchy UI on the Mac.
- Unpairing: Forget This Mac on the phone, or Unpair in Patchy UI's Settings › Remote.
- Preview shows "can't open": the server must be running; after Refresh Certificates, try again.
- Contact: the site's usual contact form.
