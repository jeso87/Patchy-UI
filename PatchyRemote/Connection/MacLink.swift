import Foundation
import Observation
import PatchyRemoteKit

/// One paired Mac as the screens see it. `LiveMacLink` wraps PatchyRemoteKit's `RemoteClient`;
/// `DemoMacLink` is a made-up Mac for `-PatchyRemoteDemo YES`. Both are `@Observable`, so views
/// that read these properties update when they change.
@MainActor
protocol MacLink: AnyObject {
    var mac: RemotePairedMac { get }
    var status: RemoteClient.Status { get }
    var state: RemoteState? { get }
    func connect(hello: RemoteHello)
    func disconnect()
    func send(_ command: RemoteCommand) async throws -> RemoteResult
    /// A relay for the in-app browser to this Mac; nil when it can't preview (not connected, or a
    /// Mac without Preview). The demo Mac has none and shows made-up pages.
    func previewRelay() -> PreviewRelay?
}

extension MacLink {
    /// Sends a command and turns a `.failure` answer into a thrown `RemoteFailure`, so callers
    /// handle every failure in one place.
    func perform(_ command: RemoteCommand) async throws -> RemoteResult {
        let result = try await send(command)
        if case .failure(let failure) = result { throw failure }
        return result
    }

    func listFolder(_ path: String?) async throws -> RemoteFolderListing {
        guard case .folder(let listing) = try await perform(.listFolder(path: path)) else {
            throw RemoteFailure(code: .failed, message: String(localized: "Your Mac sent an answer Patchy Remote didn’t expect. Try again."))
        }
        return listing
    }

    func createFolder(in parent: String, named name: String) async throws -> RemoteFolderListing {
        guard case .folder(let listing) = try await perform(.createFolder(parent: parent, name: name)) else {
            throw RemoteFailure(code: .failed, message: String(localized: "Your Mac sent an answer Patchy Remote didn’t expect. Try again."))
        }
        return listing
    }

    func readLog(_ address: String, kind: RemoteLogKind, lines: Int = 300) async throws -> RemoteLog {
        guard case .log(let log) = try await perform(.readLog(address: address, kind: kind, lines: lines)) else {
            throw RemoteFailure(code: .failed, message: String(localized: "Your Mac sent an answer Patchy Remote didn’t expect. Try again."))
        }
        return log
    }

    func previewInfo() async throws -> RemotePreviewInfo {
        guard case .preview(let info) = try await perform(.previewInfo) else {
            throw RemoteFailure(code: .failed, message: String(localized: "Your Mac sent an answer Patchy Remote didn’t expect. Try again."))
        }
        return info
    }

    /// The name the screens use: the one the Mac reports, else the one saved when pairing.
    var displayName: String { state?.macName ?? mac.macName }
}

@MainActor
@Observable
final class LiveMacLink: MacLink {
    let client: RemoteClient

    init(mac: RemotePairedMac) {
        client = RemoteClient(mac: mac)
    }

    var mac: RemotePairedMac { client.mac }
    var status: RemoteClient.Status { client.status }
    var state: RemoteState? { client.state }

    func connect(hello: RemoteHello) { client.connect(hello: hello) }
    func disconnect() { client.disconnect() }
    func send(_ command: RemoteCommand) async throws -> RemoteResult { try await client.send(command) }
    func previewRelay() -> PreviewRelay? { client.previewRelay() }
}
