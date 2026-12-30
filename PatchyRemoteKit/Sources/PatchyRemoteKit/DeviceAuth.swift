import CryptoKit
import Foundation
import Security

/// Binds a connection to one identity.
///
/// The local network transport already refuses a handshake without a registered key, but
/// Network.framework doesn't say *which* pre-shared key a connection used. So every connection,
/// on any transport, starts with a challenge: the server sends a random nonce (and an ephemeral
/// public key), the phone answers with HMAC-SHA256(key, transcript), where the transcript covers the
/// nonce, the identity and both ephemeral public keys. The server checks it against the key it holds
/// for that identity right now. A connection is never treated as device X without proof of X's key.
enum DeviceAuth {
    static func randomBytes(_ count: Int = 32) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "No secure random bytes")
        return Data(bytes)
    }

    static func proof(key: Data, nonce: Data, identity: String, serverEphemeral: Data? = nil, phoneEphemeral: Data? = nil) -> Data {
        let transcript = authTranscript(nonce: nonce, identity: identity, serverEphemeral: serverEphemeral, phoneEphemeral: phoneEphemeral)
        return Data(HMAC<SHA256>.authenticationCode(for: transcript, using: SymmetricKey(data: key)))
    }

    static func verify(proof: Data, key: Data, nonce: Data, identity: String, serverEphemeral: Data? = nil, phoneEphemeral: Data? = nil) -> Bool {
        let transcript = authTranscript(nonce: nonce, identity: identity, serverEphemeral: serverEphemeral, phoneEphemeral: phoneEphemeral)
        return HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: transcript, using: SymmetricKey(data: key))
    }

    /// A short, comparable fingerprint of a key, so a connection can remember which key it proved
    /// without keeping the key itself.
    static func digest(_ key: Data) -> Data {
        Data(SHA256.hash(data: key))
    }

    private static func authTranscript(nonce: Data, identity: String, serverEphemeral: Data?, phoneEphemeral: Data?) -> Data {
        var out = Data("PatchyRemote auth v1".utf8)
        for part in [nonce, Data(identity.utf8), serverEphemeral ?? Data(), phoneEphemeral ?? Data()] {
            out.appendLengthPrefixed(part)
        }
        return out
    }
}

/// Forward secrecy for the device key handed over at pairing.
///
/// The pairing connection's TLS (PSK ciphersuite) is keyed by the invite secret alone, and the QR
/// code is easy to photograph later. So the device's long-term key is never sent in a form the
/// invite secret alone can open: both ends add an ephemeral Curve25519 key pair, each public key
/// covered by an HMAC under the invite secret (the phone's in its `auth` proof; the server's by the
/// sealed grant, whose key needs the invite secret too), and the grant's key travels sealed with
/// AES-GCM under
///
///     HKDF-SHA256(ikm: X25519(server, phone),
///                 salt: HMAC-SHA256(invite secret, transcript),
///                 info: "PatchyRemote pairing grant v1" ‖ macID ‖ deviceID)
///
/// with the transcript (nonce, both public keys, macID, deviceID) as additional data. Someone who
/// recorded the pairing and later learns the invite secret still lacks the ephemeral private keys,
/// which only ever lived in memory for that one connection.
struct PairingExchange {
    let nonce: Data
    let serverEphemeral: Data
    let phoneEphemeral: Data
    /// This side's ephemeral private key.
    private let privateKey: Curve25519.KeyAgreement.PrivateKey

    static let info = Data("PatchyRemote pairing grant v1".utf8)

    /// The server's side: its private key, and the phone's public key from `auth`. Nil if the phone's key isn't a valid key.
    init?(nonce: Data, serverPrivate: Curve25519.KeyAgreement.PrivateKey, phoneEphemeral: Data) {
        guard (try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: phoneEphemeral)) != nil else { return nil }
        self.nonce = nonce
        self.serverEphemeral = serverPrivate.publicKey.rawRepresentation
        self.phoneEphemeral = phoneEphemeral
        self.privateKey = serverPrivate
    }

    /// The phone's side: a fresh private key, and the server's public key from `challenge`.
    init?(nonce: Data, serverEphemeral: Data) {
        guard (try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverEphemeral)) != nil else { return nil }
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        self.nonce = nonce
        self.serverEphemeral = serverEphemeral
        self.phoneEphemeral = privateKey.publicKey.rawRepresentation
        self.privateKey = privateKey
    }

    private var peerPublic: Data {
        privateKey.publicKey.rawRepresentation == serverEphemeral ? phoneEphemeral : serverEphemeral
    }

    private func transcript(macID: UUID, deviceID: UUID) -> Data {
        var out = Data("PatchyRemote pairing v1".utf8)
        for part in [nonce, serverEphemeral, phoneEphemeral, macID.bytes, deviceID.bytes] {
            out.appendLengthPrefixed(part)
        }
        return out
    }

    private func sealingKey(inviteSecret: Data, macID: UUID, deviceID: UUID) throws -> SymmetricKey {
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublic)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        let salt = Data(HMAC<SHA256>.authenticationCode(for: transcript(macID: macID, deviceID: deviceID), using: SymmetricKey(data: inviteSecret)))
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Self.info + macID.bytes + deviceID.bytes, outputByteCount: 32)
    }

    /// Server: seals the device key for the wire.
    func seal(deviceKey: Data, inviteSecret: Data, macID: UUID, deviceID: UUID) throws -> Data {
        let key = try sealingKey(inviteSecret: inviteSecret, macID: macID, deviceID: deviceID)
        let box = try AES.GCM.seal(deviceKey, using: key, authenticating: transcript(macID: macID, deviceID: deviceID))
        guard let combined = box.combined else { throw CryptoKitError.incorrectParameterSize }
        return combined
    }

    /// Phone: opens the sealed device key. Throws if anything in the exchange was altered.
    func open(sealed: Data, inviteSecret: Data, macID: UUID, deviceID: UUID) throws -> Data {
        let key = try sealingKey(inviteSecret: inviteSecret, macID: macID, deviceID: deviceID)
        let box = try AES.GCM.SealedBox(combined: sealed)
        return try AES.GCM.open(box, using: key, authenticating: transcript(macID: macID, deviceID: deviceID))
    }
}

extension Data {
    mutating func appendLengthPrefixed(_ part: Data) {
        var length = UInt32(part.count).bigEndian
        Swift.withUnsafeBytes(of: &length) { append(contentsOf: $0) }
        append(part)
    }
}

extension UUID {
    var bytes: Data { withUnsafeBytes(of: uuid) { Data($0) } }
}
