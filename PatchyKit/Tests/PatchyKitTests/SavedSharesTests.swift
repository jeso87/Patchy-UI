import Foundation
import Testing
@testable import PatchyKit

@Suite struct SavedSharesTests {
    @Test func everyModeSurvivesTheFile() throws {
        let modes: [ShareMode] = [.standard, .temporary, .temporaryWithPassword, .domainWithPassword,
                                  .domainWithoutPassword, .named("client-preview", password: true),
                                  .named("demo", password: false), .anonymous]
        let folder = FileManager.default.temporaryDirectory.appending(path: "patchyui-shares-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SavedShareStore(file: folder.appending(path: "shares.json"))
        let shares = modes.enumerated().map { SavedShare(address: "site\($0.offset).test", mode: $0.element) }
        store.save(shares)
        #expect(store.load() == shares)
    }

    @Test func savingNothingRemovesTheFile() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "patchyui-shares-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SavedShareStore(file: folder.appending(path: "shares.json"))
        store.save([SavedShare(address: "a.test", mode: .standard)])
        #expect(FileManager.default.fileExists(atPath: store.file.path))
        store.save([])
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
        #expect(store.load().isEmpty)
    }

    @Test func aDamagedFileLoadsAsNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "patchyui-shares-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "shares.json")
        try Data(#"[{"address":"a.test","mode":{"kind":"teleport"}}]"#.utf8).write(to: file)
        #expect(SavedShareStore(file: file).load().isEmpty)
    }

    @Test func onlyFixedAddressesAreWorthRestoring() {
        #expect(SavedShare.isWorthRestoring(ShareAccess(url: URL(string: "https://acme.example.com")!)))
        #expect(SavedShare.isWorthRestoring(ShareAccess(url: URL(string: "https://acme.example.com")!, username: "u", password: "p")))
        #expect(!SavedShare.isWorthRestoring(ShareAccess(url: URL(string: "https://x.trycloudflare.com")!, isTemporary: true)))
    }

    @Test func restoreWaitsForTheServerAndForgetsMissingSites() {
        let share = SavedShare(address: "acme.test", mode: .domainWithPassword)
        var snapshot = PatchySnapshot()
        snapshot.sites = [Site(address: "acme.test", folder: "/tmp/acme")]
        #expect(ShareRestore.decision(for: share, snapshot: snapshot, domainConnected: true) == .wait)
        snapshot.serverRunning = true
        #expect(ShareRestore.decision(for: share, snapshot: snapshot, domainConnected: true) == .start)
        #expect(ShareRestore.decision(for: share, snapshot: snapshot, domainConnected: false) == .forget)
        snapshot.sites = []
        #expect(ShareRestore.decision(for: share, snapshot: snapshot, domainConnected: true) == .forget)
    }

    @Test func retriesStopAfterAFewTries() {
        #expect(ShareRestore.retryDelay(afterAttempt: 1) == 10)
        #expect(ShareRestore.retryDelay(afterAttempt: 4) == 60)
        #expect(ShareRestore.retryDelay(afterAttempt: 5) == nil)
    }

    @Test func passwordModesAreKnown() {
        #expect(ShareMode.domainWithPassword.asksForPassword)
        #expect(ShareMode.named("x", password: true).asksForPassword)
        #expect(!ShareMode.named("x", password: false).asksForPassword)
        #expect(!ShareMode.standard.asksForPassword)
    }
}
