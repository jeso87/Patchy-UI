# UI test agent 2: the remaining server-wide commands, live, through the real app

Read `common.md` beside this file and `uitest.md` (the first UI test agent's brief), then `PatchyRemoteUITests/LiveRemoteUITests.swift` (its helpers: launchLive, pairing, search, openSite, addSite, removeSite, cleanUp) and the iOS views for button labels.

**You own:** a new file `PatchyRemoteUITests/LiveServerUITests.swift` only (copy the helpers you need, or make the existing private helpers internal in LiveRemoteUITests.swift with no behaviour change; that file is yours too now).

**Why the app:** the test client on the Mac is waiting on a Little Snitch alert; the Simulator app ("Patchy Remote (iOS)") is already allowed.

**Approved by the user for this run only, each undone right after:**
1. **Switch PHP and back:** from the server card's PHP menu pick another installed version (read the Mac's current one first; it's 8.5), wait for the server line to show it, then switch back to the original and wait for it.
2. **Refresh certificates** (the app's Refresh Certificates…, with its confirmation), wait for it to finish and the server to show Running again.
3. **Share on 87dash.com:** add a throwaway site `patchyui-remote-domain.test` in a new folder `~/patchyui-remote-domain-<unixtime>` (New Folder in the browser), share it with the choice that uses the site's own address on the domain **without a password** (the Mac's "Share at <address>"-style choice; not trycloudflare, not Change Address, not random), check the share card shows a URL ending in `.87dash.com`, Stop Sharing, then Remove Site. tearDown removes the site if a step fails; tell the lead the folder path so it gets deleted.
4. **Set Up Faster Images:** open a real Total CMS site whose site screen shows the Images row with Set Up Faster Images (search the list; read-only otherwise), tap it, confirm, wait for the row to change to the ready text. The lead removes the ini file afterwards. If no site shows the button (already set up, or none qualifies), report that and skip.

Nothing else: no Stop server, no other sites changed, no groups, no other share choices.

**Pairing:** the Simulator's earlier pairing may be gone after reinstall. Ask the lead with `hc send t1j "NEED INVITE"`; the lead writes a fresh one to `/private/tmp/claude-502/s/095778979514/scratchpad/invite.txt`. Run with `-derivedDataPath build-uitest`, on the lead's iPhone 17 (UDID in `/private/tmp/claude-502/s/095778979514/scratchpad/sim-udid.txt`; boot it if needed and shut it down when you're done). Only XCUITest and `xcrun simctl`, never mouse clicks; leave Device Hub running.

Gate the test behind `PATCHY_REMOTE_LIVE_SERVER=1` so it never runs by accident.

**Report** with `hc send t1j "DONE uitest-server: ..."`: each step's result with what the app showed (versions, URL), timings, and anything left to undo.
