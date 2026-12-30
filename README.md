<div align="center">

<img src="docs/icon.png" width="128" alt="">

# Patchy UI

**Host websites on your Mac without opening Terminal.**
A native macOS window and menu bar item for [Patchy](https://github.com/joeworkman/patchy).

[![Download](https://img.shields.io/github/v/release/jeso87/Patchy-UI?label=download&color=B85207)](https://github.com/jeso87/Patchy-UI/releases/latest/download/PatchyUI.dmg)
[![Platform](https://img.shields.io/badge/macOS-14%2B-DC701C)](#requirements)
[![License](https://img.shields.io/badge/license-MIT-2B2622)](LICENSE)

<!-- GitHub honours prefers-color-scheme in <picture>, so the screenshot follows the reader's theme. -->
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/main-window-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/main-window-light.png">
  <img src="docs/screenshots/main-window-dark.png" width="760" alt="Patchy UI's main window. The sidebar lists sites in groups, with a mark beside any that need attention; the selected site shows Copy Address, Open in Browser, Share and More buttons, then its folder, group, secure connection, whether it is reachable, and today's errors and visits.">
</picture>

</div>

[Patchy](https://github.com/joeworkman/patchy) is Joe Workman's command-line
tool that turns a Mac into a local web server for PHP sites: Apache, mod_php,
local HTTPS and friendly `.test` addresses, one command per site. Patchy UI
puts all of that behind a window, for people who would rather click than type.

Patchy UI does not replace Patchy. Patchy does the real work and stays the
source of truth; this app asks Patchy what it has set up and runs Patchy's own
commands for you. It is free, open source, and not affiliated with Joe Workman.

## What it does

- **See every site at a glance.** Each site shows its address, its folder,
  whether its secure connection is healthy, and whether it is reachable right
  now. Problems show up in the list without opening anything.
- **Add a site in two decisions:** what to call it, and which folder holds its
  files. Type `mysite` and you get `https://mysite.test`.
- **Change a site's folder** without removing and re-adding it. Nothing is
  moved or deleted.
- **Remove a site.** The address stops working; the folder stays where it is.
- **Share a site at a public link** so someone else can see it, for example a
  client reviewing a preview. One click gives a temporary link that works until
  you stop sharing. If you've set up your own domain with
  `patchy share setup`, Share asks each time: the site's own address on your
  domain (with or without a password, and you can change the name before the
  domain), a random address on your domain that is new each time (with or
  without a password), or an anonymous trycloudflare.com link. Settings can
  disconnect the domain again.
  With Open Patchy UI when I log in turned on (Settings › General), sites you
  were sharing at your domain's addresses are shared again when the app next
  opens, for example after a restart, so links you've sent keep working. A
  link with a password comes back with a new password. Random and
  trycloudflare.com links aren't brought back, since they'd get new addresses.
  Stop Sharing, or stopping the server, means the site isn't shared again.
  To keep Open at Login but not share again, turn off Share sites again when
  Patchy UI opens, just below it.
  Sharing needs Cloudflare's free `cloudflared`; the app offers to install it.
- **Start a Total CMS 3 site** (on by default; turn it off in
  Settings › General). New Site then offers to install Total CMS 3 with
  Composer into an empty folder you choose, with its layout, starter, frontend
  tools and Git templates as options, and adds the site with the project's
  `public` folder. The app installs Composer with Homebrew if it's missing.
  Set your own starting options in Settings › General.
- **Update Composer sites.** A site whose folder (or, for a `public` folder,
  the folder above it) has a `composer.json` gets an Update button that runs
  `composer update`: "Update Total CMS" for Total CMS projects, "Update
  Packages" otherwise. Composer runs with the PHP version the server uses.
- **Faster images for Total CMS.** Total CMS releases that include libvips
  resize images several times faster, and can make JPEG XL images, when PHP
  can load it. For those sites the overview shows an Images row, and Set Up
  Faster Images installs `vips` with Homebrew, turns on `ffi.enable` for the
  server's PHP version, and restarts the server. The setting is one file of
  its own, `conf.d/patchy-ui-imageworks.ini` in that PHP version's settings
  folder (for example `/opt/homebrew/etc/php/8.5/conf.d`); `php.ini` isn't
  edited. Delete the file and restart the server to undo it. Each PHP version
  has its own settings, so after switching PHP the row offers it again.
- **Group related sites,** such as one customer's domain and subdomains. Groups
  show in the sidebar and as headings in the menu bar panel. The app suggests groups
  for sites that look related, and never groups anything by itself. Groups
  belong to Patchy UI only; Patchy itself is not changed.
- **Start, stop and restart the server** from the toolbar's status menu or the
  menu bar. If some addresses stop pointing at your Mac, one Repair button
  fixes them.
- **Read the logs.** Each site's page counts today's errors and visits; its
  Errors and Visits tabs show them live, with filtering, pause, and copy.
- **Switch PHP version** between the versions Homebrew has installed, from the
  toolbar's status menu or Settings.
- **Refresh certificates** when they get close to expiring.
- **Set up password-free mode once,** so everyday changes stop asking for your
  Mac password. Or skip it, and the app asks for your password when a change
  needs it.
- **Menu bar panel** with the server's status, start/stop, and every site,
  problems first. Type part of a site's name and press Return to open it. Set a
  keyboard shortcut in Settings to open the panel from any app without touching
  the mouse. It keeps running when the window is closed.
- **In your language.** Patchy UI is available in 36 languages and follows
  the language set for it in System Settings › General › Language & Region.
  Patchy's own messages, shown under Show Details, stay in English. The
  translations are machine-made; corrections are welcome as pull requests to
  `translations/<lang>.json`.

  Arabic, Catalan, Chinese (Simplified), Chinese (Traditional, Hong Kong),
  Chinese (Traditional, Taiwan), Croatian, Czech, Danish, Dutch, English,
  Finnish, French, German, Greek, Hebrew, Hungarian, Icelandic, Italian,
  Japanese, Korean, Norwegian Bokmål, Norwegian Nynorsk, Persian, Polish,
  Portuguese (Brazil), Portuguese (Portugal), Romanian, Russian, Slovak,
  Slovenian, Spanish, Swedish, Thai, Turkish, Ukrainian and Vietnamese.

<div align="center">
<img src="docs/screenshots/add-site-dark.png" width="760" alt="The Add Site sheet: a large address field showing harbor-cafe with .test added, the folder the site's files live in, a group picker, and a checkbox to also answer at www.">
</div>

Real web addresses are allowed (`mycompany.com`), with a clear warning first:
while the server runs, your Mac shows the local copy and cannot reach the live
site.

## Requirements

- macOS 14 or later
- [Homebrew](https://brew.sh)
- [Patchy](https://github.com/joeworkman/patchy), installed with Homebrew:

  ```bash
  brew install joeworkman/patchy/patchy
  ```

If Patchy is missing, Patchy UI says so and shows this command. It does not
install Homebrew or Patchy for you.

## Install

Download [PatchyUI.dmg](https://github.com/jeso87/Patchy-UI/releases/latest/download/PatchyUI.dmg),
open it, and drag Patchy UI to Applications. The app is signed and notarized.

## Version numbers follow Patchy

**Patchy UI's version is the Patchy release it was made for.** Patchy UI 1.3.0
supports Patchy 1.3.0, and needs at least that release.

Patchy UI works by running Patchy's commands and reading their machine-readable
(`--json`) output, so it is only dependable when the two match. Each Patchy release gets a
matching Patchy UI release, built and tested against it.

- If the versions match, there is nothing to see.
- If Patchy is **newer** than the app, the app warns you and offers to check
  for an update. Most things will probably still work, but that Patchy release
  has not been tested with this app.
- If Patchy is **older** than the app, the app warns you and gives you the
  command to update Patchy (`brew upgrade joeworkman/patchy/patchy`).

A fix to Patchy UI alone, for the same Patchy release, adds a fourth number:
1.3.0.1 still means "made for Patchy 1.3.0".

The current versions are always in Patchy UI › About Patchy UI.

## Updates

Patchy UI checks for a new version once a day using
[Sparkle](https://sparkle-project.org), and you can check any time with
**Check for Updates…** in the Patchy UI menu or Settings › General. There is no setting to turn the daily check off,
because an out-of-date app is the thing most likely to cause problems after a
Patchy upgrade. Installing an update is never automatic: you are always shown
what changed and asked first.

Updates are downloaded from this repository's GitHub releases and verified
against a signing key built into the app before they are installed.

## What it does and doesn't do

**Network.** The daily update check, and the download if you accept an update,
are the only network requests Patchy UI makes on its own. When you share a
site, Patchy runs Cloudflare's `cloudflared`, and visitors to the link reach
your site through Cloudflare until you stop sharing or quit the app (with Open
at Login on, the app shares those sites again when it next opens, unless
Share sites again when Patchy UI opens is off). Installing
Total CMS or clicking Update runs Composer, which downloads packages from
Packagist and GitHub (and Total CMS's servers). It has no
analytics, no accounts and no telemetry.

**Firewall apps.** If you use Little Snitch, LuLu or a similar app, it asks
about `cloudflared` the first time you share. Sharing needs only its outgoing
connections, so you can deny incoming ones. Homebrew's `cloudflared` isn't
code-signed, so a rule for Patchy UI doesn't cover it, and the firewall may ask
again after `cloudflared` is upgraded. If the firewall blocks it, sharing fails
and the message suggests allowing `cloudflared` to connect.

**Your Mac password.** Some changes need administrator rights: setting up
password-free mode, creating the first certificate, and refreshing
certificates. Without password-free mode, so does every change that updates
your addresses: starting or stopping the server, and adding or removing a
site. When that happens the app asks for your Mac password in its own
window, checks it with macOS, and hands it to `sudo` for that one task. It is
never written to disk, never logged, and forgotten as soon as the task ends.

**Password-free mode** is Patchy's own `patchy trust`. It installs a small
root-owned helper that can do exactly one thing — update Patchy's lines in
`/etc/hosts` — and lets Patchy run it without a password. Patchy UI does not
add any privileged components of its own.

**Your files.** Patchy UI never moves or deletes a site's folder. Removing a
site removes its address, certificate and server configuration only.

**Changing a folder** runs Patchy's `patchy folder`, which checks the change
and leaves the site as it was if Apache rejects it.

**Not sandboxed.** The app has to run Homebrew's tools and read files under
the Homebrew prefix, which the App Sandbox does not allow. That is also why it
is distributed here and not on the Mac App Store.

**Not included:** installing Homebrew, Patchy, PHP versions or PHP extensions
(the exceptions are `cloudflared`, installed with Homebrew when you ask to
share a site, Composer, installed with Homebrew when you install Total CMS
or update a Composer site, and `vips`, installed when you set up faster
images);
editing `httpd.conf` or `php.ini` (setting up faster images adds the one
`ffi.enable` file described above, beside `php.ini`); turning password-free mode off (use
`patchy untrust`).

## Building from source

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

```bash
git clone https://github.com/jeso87/Patchy-UI.git
cd Patchy-UI
xcodegen generate
open "Patchy UI.xcodeproj"
```

Or from the command line:

```bash
xcodebuild -project "Patchy UI.xcodeproj" -scheme "Patchy UI" -configuration Debug -derivedDataPath build build
open "build/Build/Products/Debug/Patchy UI.app"
```

To build under your own Apple developer account, change `DEVELOPMENT_TEAM` in
`project.yml` and regenerate. The Xcode project is generated from
`project.yml`; change settings there, not in Xcode.

### Tests

The logic lives in a Swift package, `PatchyKit`, with its own tests:

```bash
cd PatchyKit
swift test
```

These use a stand-in `patchy` script and never touch a real install. One
further test runs against the real Patchy on your Mac: it adds a throwaway
site, changes its folder and removes it, restarting Apache three times. It
only runs when asked for:

```bash
PATCHY_LIVE_TEST=1 swift test --filter LiveTests
```

### How it's put together

- **`PatchyKit/`** — everything that isn't UI. It reads Patchy's state with
  `patchy status --json` and `patchy list --json`, and makes every change by
  running the `patchy` command with `--json`, so failures arrive as stable
  error codes rather than text to match. It never reads Patchy's own files.
- **`PatchyUI/`** — the SwiftUI app: main window, menu bar item, settings.

`CLAUDE.md` has a fuller description for contributors, including the facts
about Patchy that shape the app.

## Releasing

For maintainers. `scripts/release.sh` tests, archives, signs with Developer ID,
notarizes, builds the DMG and regenerates the update feed (`appcast.xml`). It
publishes nothing; it ends by printing the GitHub steps that are left.

Before running it:

1. Upgrade Patchy to the release being supported, and test against it.
2. Set `MARKETING_VERSION` in `project.yml` to that Patchy version.
3. Raise `CURRENT_PROJECT_VERSION` in `project.yml`. Sparkle compares this
   number, not the version, so it must go up every time.
4. Write `docs/release-notes/<version>.md`. Sparkle shows it to every user.

The script refuses to continue if the Patchy installed on the build Mac is not
the version the release claims to support.

The update feed is served by GitHub Pages from `appcast.xml` on the default
branch, and each release's DMG is attached to its GitHub release.

## Credits

Patchy UI is made by [Joshua Omilian](https://joshuaomilian.ca).

Patchy is made by [Joe Workman](https://github.com/joeworkman). Patchy UI
would be nothing without it.

Updates are handled by [Sparkle](https://sparkle-project.org) (MIT license).

## License

MIT — see [LICENSE](LICENSE).
