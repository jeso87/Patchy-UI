import Foundation
import Testing
@testable import PatchyRemoteKit

@Suite struct ContractTests {
    @Test func inviteRoundTrips() throws {
        let invite = RemotePairingInvite(macID: UUID(), macName: "Studio", serviceName: "Studio", hosts: ["100.64.0.2"],
                                         port: 52_000, secret: Data(repeating: 7, count: 32),
                                         expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(invite.encoded.hasPrefix(RemotePairingInvite.prefix))
        #expect(RemotePairingInvite(encoded: invite.encoded) == invite)
        #expect(RemotePairingInvite(encoded: "nonsense") == nil)
    }

    @Test func messagesRoundTrip() throws {
        let messages: [RemoteMessage] = [
            .request(RemoteRequest(command: .share(address: "a.test", mode: .named("demo", password: true)))),
            .request(RemoteRequest(command: .addSite(RemoteAddSite(name: "x", folder: "/Users/me/x")))),
            .response(RemoteResponse(id: UUID(), result: .failure(RemoteFailure(code: .passwordRequired, message: "m")))),
            .state(RemoteState(macName: "Mac", appVersion: "1.5.1.5", sites: [RemoteSite(address: "a.test", folder: "/x",
                    share: RemoteShare(phase: .sharing, mode: .domainWithPassword, url: "https://a.example.com"))])),
        ]
        for message in messages {
            let data = try JSONEncoder().encode(message)
            #expect(try JSONDecoder().decode(RemoteMessage.self, from: data) == message)
        }
    }
}
