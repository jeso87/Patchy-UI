# Rules for every Remote agent

- Read `CLAUDE.md` (repo root) and `docs/design/specs/2026-12-30-remote-design.md` first. The spec is the design; follow it.
- Branch `remote` in `/Users/iomili/Developer/Apps/Patchy UI`. Three agents work in this one folder at once. Edit **only the files you own** (listed in your brief). If you need a change elsewhere (the contract in `RemoteProtocol.swift`/`RemoteTransport.swift`, `project.yml`), don't make it: send the lead a message describing it.
- **Don't commit, push, or switch branches.** The lead commits.
- Xcode: prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Use your own derived data folder (given in your brief), never `build/`, so builds don't collide. Don't run `xcodegen generate` (the lead does; ask if you add or remove files and the project needs regenerating — files inside existing source folders are picked up after the lead regenerates).
- **This Mac is a live Patchy install with ~26 real client sites.** Never run `patchy` commands, never launch Patchy UI against the real Patchy, never start/stop/restart the server, never add/remove sites. Use demo modes, fakes and unit tests. The lead does the live end-to-end test.
- Never install Chrome/Chromium. If you boot an iOS Simulator, shut it down when you're done (`xcrun simctl shutdown <udid>`), and only the ones you booted.
- Never log or print keys or secrets.
- Plain-language copy for people who don't use Terminal.
- When done or blocked, report with: `hc send t1j "<one paragraph: what you did, files, checks run and their results, anything left>"`. Don't start sub-agents.
