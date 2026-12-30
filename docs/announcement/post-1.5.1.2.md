# Patchy UI 1.5.1.2: start a Total CMS 3 site with one checkbox

Hi everyone,

If you build with **Total CMS 3** on a Mac, starting a new local site just got a lot shorter. **Patchy UI**, my free Mac app for Joe's Patchy, can now install Total CMS for you and keep it up to date, with no Terminal and no Composer commands.

**[Download Patchy UI](https://github.com/jeso87/Patchy-UI/releases/latest/download/PatchyUI.dmg)**

If you already have the app, choose **Check for Updates…**, or wait for the daily check. Update Patchy first: `brew upgrade joeworkman/patchy/patchy`

### Install Total CMS 3 from New Site

Click **+**, type a name, choose an empty folder, and tick **Install Total CMS 3**. Then pick how you want it set up:

![New Site with Install Total CMS 3 ticked](screenshot-new-site-total-cms.png)

- **Layout:** *Whole site*, or *Under /tcms/* to keep the rest of the site free for your own frontend.
- **Starter:** *None*, *Minimal*, *Blog*, *Business* or *Portfolio*.
- **Frontend tools (Vite)**, if you want them.
- **Keep templates in Git**, so your Site Builder templates live in a `builder/` folder you can commit and edit in your own editor.

**Your own defaults:** set the options you usually want in **Settings › General** (*New Total CMS sites start with*), and New Site starts with them every time. You can still change them for any one site. Keep templates in Git starts off.

Click **Add Site**. Patchy UI runs Total CMS's own installer, points the site at the project's `public` folder, and opens it in your browser at the setup wizard. The address ends in `.test`, so every Total CMS Pro feature works locally without a license.

A few details that matter:

- **No Composer? No problem.** If Composer isn't on your Mac, Patchy UI installs it with Homebrew first.
- **The right PHP.** Composer runs with the PHP your server is using, not whatever `php` happens to be in Terminal, so packages match what your site actually runs on. Total CMS 3 needs PHP 8.2 or newer, and the app tells you if you need to switch.
- **Frontend tools without Node** are installed but not built. The app tells you, and you can build them later.
- **If something fails,** nothing is half added. You get a plain explanation, and **Show Details** has Composer's exact output.

### Update Total CMS with one click

Any site that uses Composer now has an update button at the top of its page. For a Total CMS site it says **Update Total CMS**. It runs `composer update`, so your plugins are updated too, again with your server's PHP. Other Composer sites get **Update Packages**.

![The Update Total CMS button on a site](screenshot-update-total-cms.png)

### Don't use Total CMS?

You can hide the checkbox in **Settings › General**. The update button only appears on sites that have a `composer.json`.

### Also in this release

**Patchy 1.5.1** fixes first-time setup on a Mac that has never run Patchy before. If you or a client tried Patchy recently and setup failed with an Apache error, update and try again. Thanks to Joe for turning that fix around so quickly.

### What you need

- macOS 14 or later
- Homebrew
- Patchy 1.5.1: `brew install joeworkman/patchy/patchy`, or `brew upgrade joeworkman/patchy/patchy` if you already have it

Patchy UI is free and open source (MIT): https://github.com/jeso87/Patchy-UI. Patchy is Joe's: https://github.com/joeworkman/patchy. Try it on your next Total CMS project, and let me know how it goes. Questions, bugs and wishes are welcome here.

Joshua
