import CryptoKit
import Foundation
import Security

/// Binds a connection to one identity.
///
/// The local network transport already refuses a handshake without a registered key, but
/// Network.framework doesn't say *which* pre-shared key a connection used. So every connection,
/// on any transport, starts with a challenge: the server sends a random nonce, the phone answers
/// with HMAC-SHA256(key, nonce ‖ identity). The server checks it against the key it holds for that
/// identity right now. A connection is never treated as device X without proof of X's key.
enum DeviceAuth {
    static func randomBytes(_ count: Int = 32) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "No secure random bytes")
        return Data(bytes)
    }

    static func proof(key: Data, nonce: Data, identity: String) -> Data {
        let code = HMAC<SHA256>.authenticationCode(for: nonce + Data(identity.utf8), using: SymmetricKey(data: key))
        return Data(code)
    }

    static func verify(proof: Data, key: Data, nonce: Data, identity: String) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: nonce + Data(identity.utf8), using: SymmetricKey(data: key))
    }
}
