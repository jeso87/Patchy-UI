# Weavers Space (reply under Joe's Patchy 1.3.0 post)

## Patchy UI 1.3.0: sharing, and a faster menu bar

Patchy UI 1.3.0 is out, made for Joe's Patchy 1.3.0. If you already have the app, choose **Check for Updates…**, or wait for the daily check. Update Patchy first: `brew upgrade joeworkman/patchy/patchy`

**[Download Patchy UI](https://github.com/jeso87/Patchy-UI/releases/latest/download/PatchyUI.dmg)**

First, a big thank-you to Joe. My proof of concept for sharing was just that, a proof of concept. Joe turned it into the real thing: stable addresses on your own domain, passwords made for each share, temporary addresses, and a share that cleans up its DNS records by itself when it stops. He also gave Patchy a proper `--json` mode, which made the second half of this update possible. Thanks also to Jochen Abitz for the idea in the first place.

### Share a site at a public link

Click **Share** on any site and send the link to a client. No uploading, no staging server.

- If you've connected your own Cloudflare domain (`patchy share setup yourdomain.com` in Terminal), Share asks each time: your site's own address on that domain **with a password** or **without one**, or a **temporary address** that's new each time.
- **Copy Address and Password** puts everything your client needs on the clipboard, ready to paste.
- The link stops working when you click Stop Sharing, stop the server or quit the app.

### A new menu bar panel

The menu bar menu is now a panel built for getting to your sites fast.

- **Type part of a site's name and press Return** to open it in your browser. The arrow keys move through the list.
- **Set a keyboard shortcut** in Settings › General and open the panel from any app, so you can open any site without touching the mouse.
- Sites that need attention come first, then your groups. Server controls are at the top, and shared sites show with Copy Link and Stop Sharing.

### Under the hood

Patchy UI now gets everything from Patchy's new `--json` commands instead of reading Patchy's files, just as Joe recommends for apps and AI agents. Future Patchy releases are much less likely to break it.

Thanks again, Joe. Questions, bugs and wishes are welcome here.

Joshua

---

# Stacks for All

## Patchy UI 1.3.0: share local sites with clients, and open any site from the keyboard

Hi everyone,

If you build sites on a Mac, you might know Joe Workman's **Patchy**, a free, open source tool that runs your local sites with real HTTPS and friendly addresses like `https://mysite.test`. **Patchy UI** is my free Mac app that puts a window and a menu bar panel on top of it, so you never need Terminal.

Joe just released **Patchy 1.3.0** with public sharing, and **Patchy UI 1.3.0** brings it to the app.

**[Download Patchy UI](https://github.com/jeso87/Patchy-UI/releases/latest/download/PatchyUI.dmg)**

### Share a site at a public link

Show a client a preview straight from your Mac. Click **Share** on a site and send them the link. It works through Cloudflare and stops when you stop sharing.

- **With your own domain** connected (a domain on Cloudflare, set up once with `patchy share setup yourdomain.com`), each site gets its own address, like `https://clientsite.yourdomain.com`. You can add a password, made fresh for each share, or use a temporary address that's new each time.
- **Without a domain,** you get a free temporary link.
- **Copy Address and Password** gives you a ready-to-paste message for your client.

### A new menu bar panel

- **Type a few letters of a site's name and press Return** to open it in your browser.
- **Give it a keyboard shortcut** in Settings and open any site from any app, no mouse needed.
- Sites with a problem are listed first, then your groups, with Start, Stop and Restart at the top.

### What you need

- macOS 14 or later
- Homebrew
- Patchy 1.3.0: `brew install joeworkman/patchy/patchy`, or `brew upgrade joeworkman/patchy/patchy` if you have it

### Credit where it's due

All the hard work here is Joe's. Patchy does the real work, and the sharing in 1.3.0 is his: stable addresses, passwords, and cleaning up after itself on Cloudflare. I wrote an early proof of concept, and Joe turned it into something solid. Thanks also to Jochen Abitz for the idea. Patchy is at https://github.com/joeworkman/patchy.

Patchy UI is free and open source (MIT): https://github.com/jeso87/Patchy-UI. I'd love to hear how it goes.

Joshua
