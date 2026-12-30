// swift-tools-version: 5.10
import PackageDescription

// The Remote's shared half: the messages a paired iPhone or iPad and Patchy UI on the Mac exchange,
// pairing, and the encrypted connection between them. Foundation, Network and CryptoKit only, so it
// builds for both platforms and its tests run with `swift test` on the Mac.
let package = Package(
    name: "PatchyRemoteKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "PatchyRemoteKit", targets: ["PatchyRemoteKit"])],
    targets: [
        .target(name: "PatchyRemoteKit"),
        .testTarget(name: "PatchyRemoteKitTests", dependencies: ["PatchyRemoteKit"]),
    ]
)
