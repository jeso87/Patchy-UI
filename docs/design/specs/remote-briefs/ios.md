# iOS agent: the Patchy Remote app

Read `common.md` beside this file first.

**You own:** everything under `PatchyRemote/` (Info.plist is generated from `project.yml`; ask the lead for plist changes).

**Do:** the "iOS app" section of the spec. SwiftUI, iOS 17+, iPhone and iPad. Pairing (VisionKit scanner + paste code), Keychain storage of `RemotePairedMac`, Macs list, Mac screen (server controls, PHP menu, grouped site list, search), site screen (share card and Share menu with the Mac's choices, copy/share, stop, change folder, remove with confirmation), Add Site with a Mac folder browser and New Folder, errors and reconnect banner. Wrap `RemoteClient` behind your own protocol so a demo fake (`-PatchyRemoteDemo YES`, made-up sites like the Mac's demo: northwind.test, harbor-yoga.test, bakery-demo.test…) drives the same UI. Match the Mac app's tone and its copy where the same thing is said (look at `PatchyUI/Views/*.swift` and `PatchyUI/ShareCopy.swift` or wherever `ShareCopy.choices` lives).

The transport bodies are being written at the same time by another agent; build against the signatures in `RemoteTransport.swift` and use the demo fake to develop.

**Checks:** `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project "Patchy UI.xcodeproj" -scheme "Patchy Remote" -destination 'generic/platform=iOS Simulator' -derivedDataPath build-ios build`. Then run it in an iPhone and an iPad Simulator in demo mode and screenshot each main screen (`xcrun simctl io <udid> screenshot`), look at them, fix layout problems. Put screenshots in `/Users/iomili/Developer/Apps/Patchy UI/build-ios/screens/`. Shut down the simulators you booted when done.

**Derived data:** `build-ios`.
