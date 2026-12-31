import Foundation
import Testing
@testable import PatchyKit

@Suite struct LocalCATests {
    @Test func pemBecomesDER() {
        let der = Data([0x30, 0x82, 0x01, 0x0A, 0xFF, 0x00, 0x7F])
        let pem = "junk before\n-----BEGIN CERTIFICATE-----\n\(der.base64EncodedString())\n-----END CERTIFICATE-----\n"
        #expect(PatchyClient.certificateDER(fromPEM: pem) == der)
    }

    @Test func onlyACertificateIsRead() {
        #expect(PatchyClient.certificateDER(fromPEM: "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----") == nil)
        #expect(PatchyClient.certificateDER(fromPEM: "") == nil)
    }
}
