# Patchy UI: a free Mac app for Patchy, no Terminal needed

Hi everyone,

I've been using Joe's Patchy for my local sites and I love it. But I kept thinking about the people who would get a lot out of it and never will, because it lives in Terminal. So I built a Mac app that sits on top of it.

**Patchy UI** gives Patchy a window and a menu bar item. It's free, open source, and you can download it today.

**[Download Patchy UI](https://github.com/jeso87/Patchy-UI/releases/latest/download/PatchyUI.dmg)**

## What you can do with it

- **See every site at a glance.** Each one shows its address, its folder, whether its secure connection is healthy, and whether it's reachable right now.
- **Add a site in two decisions:** what to call it and which folder holds its files. Type `mysite` and you get `https://mysite.test`.
- **Change a site's folder** without removing and re-adding it.
- **Group related sites,** like a client's domain and its subdomains.
- **Start, stop and restart the server** from the toolbar or the menu bar.
- **Read each site's errors and visits** live, with filtering.
- **Switch PHP version** between the ones you have installed.
- **Refresh certificates** before they expire.
- **Set up password-free mode once,** so everyday changes stop asking for your Mac password.

## If you already use Patchy

Nothing changes. Patchy UI doesn't replace Patchy or keep its own copy of anything. It reads what Patchy has already set up and runs Patchy's own commands when you click something. Open the app and your existing sites are already there. You can keep using the `patchy` command alongside it whenever you like.

## What you need

- macOS 14 or later
- Homebrew
- Patchy, installed with Homebrew (`brew install joeworkman/patchy/patchy`)

The app doesn't install Homebrew or Patchy for you. If Patchy is missing, it tells you and shows the command.

## Good to know

- The app's version number matches the Patchy release it was built and tested against. Patchy UI 1.2.1 is for Patchy 1.2.1. If the two drift apart, the app tells you.
- It checks for updates once a day. That is the only thing it uses the network for. No accounts, no analytics.
- It never moves or deletes your site folders. Removing a site only removes its address.
- It's signed and notarized, and the source is on GitHub under the MIT license: https://github.com/jeso87/Patchy-UI

This is my own project and isn't affiliated with Joe, but it wouldn't exist without his work on Patchy. Thank you, Joe.

If you try it, I'd love to hear how it goes, especially if you've been putting off Patchy because of the Terminal. Reply here with questions, bugs or things you wish it did.

Joshua
Did