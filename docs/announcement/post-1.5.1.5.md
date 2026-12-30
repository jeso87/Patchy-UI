# Patchy UI 1.5.1.5: shared sites come back after a restart

Hi everyone,

If you share local sites with clients through your own domain, this one's for you. Until now a restart, or quitting **Patchy UI**, ended every share, and the links you'd sent stopped working until you shared each site again. Now they come back on their own.

**[Download Patchy UI](https://github.com/jeso87/Patchy-UI/releases/latest/download/PatchyUI.dmg)**

If you already have the app, choose **Check for Updates…**, or wait for the daily check.

### Shared sites come back after a restart

Turn on **Open Patchy UI when I log in** in **Settings › General**. From then on, the sites you were sharing when Patchy UI quit are shared again when it next opens, at the same addresses, so the links you've already sent keep working.

![A site shared at its own address on your domain](screenshot-share-restore.png)

A few details that matter:

- **It waits for the server.** Shares start again once your Patchy server is running. If the network isn't ready yet, which is common right after logging in, it tries again for a couple of minutes.
- **Password links get a new password.** A share with a password comes back with a new one, and Patchy UI tells you so. Use **Copy Address and Password** to send it.
- **Only fixed addresses come back.** Random addresses and trycloudflare.com links aren't brought back, since they'd get new addresses anyway.
- **Stopping means stopped.** If you stop a share, stop the server or remove the site, it won't come back. Neither will a share from a domain you've since disconnected.

It's your choice: to keep Open at Login but not share again, turn off **Share sites again when Patchy UI opens**, just below it.

![Settings › General with the new switch under Open Patchy UI when I log in](screenshot-share-restore-settings.png)

### Faster images for the Total CMS 3 beta

Total CMS 3 sites built on its PHP 8.4 releases can process images with **libvips**, which is faster and adds JPEG XL. Their overview now shows an **Images** row, and **Set Up Faster Images** installs libvips and turns it on for your server's PHP.
![The Images row on a Total CMS site](screenshot-faster-images.png)

### Settings from the sidebar

A gear at the bottom of the sidebar, next to the site count, opens Settings.

### What you need

- macOS 14 or later
- Homebrew
- Patchy 1.5.1: `brew install joeworkman/patchy/patchy`, or `brew upgrade joeworkman/patchy/patchy` if you already have it

Patchy UI is free and open source (MIT): https://github.com/jeso87/Patchy-UI. Patchy is Joe's: https://github.com/joeworkman/patchy. Questions, bugs and wishes are welcome here.

Joshua
