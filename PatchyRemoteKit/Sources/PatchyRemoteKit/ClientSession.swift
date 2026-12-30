import Foundation

/// The phone's end of one authenticated connection, on any `RemoteChannel`: answers the server's
/// challenge, matches responses to requests by id, times requests out, and passes `.state` on.
@MainActor
final class ClientSession {
    let channel: RemoteChannel
    var onState: ((RemoteState) -> Void)?
    /// Called once when the channel closes.
    var onClose: ((Error?) -> Void)?

    private var pending: [UUID: CheckedContinuation<RemoteResult, Error>] = [:]
    private var challengeWaiter: CheckedContinuation<Data, Error>?
    private var receivedNonce: Data?
    /// Set when the server refused the connection as a whole.
    private var connectionFailure: RemoteFailure?
    private(set) var isClosed = false

    static let lostConnection = RemoteFailure(code: .failed, message: "The connection to the Mac was lost.")
    static let tooLarge = RemoteFailure(code: .invalid, message: "That's too much to send to the Mac at once.")
    static let noAnswer = RemoteFailure(code: .failed, message: "Patchy UI on the Mac didn't answer in time.")

    init(channel: RemoteChannel) {
        self.channel = channel
        channel.onClose = { [weak self] error in self?.closed(error) }
        channel.onFrame = { [weak self] frame in self?.received(frame) }
        if channel.isClosed { closed(nil) }
    }

    /// Answers the server's challenge for `identity` with `key`.
    func authenticate(identity: String, key: Data, timeout: Duration = RemoteLimits.handshakeTimeout) async throws {
        let nonce: Data
        if let receivedNonce {
            nonce = receivedNonce
        } else {
            nonce = try await withCheckedThrowingContinuation { continuation in
                if isClosed { continuation.resume(throwing: connectionFailure ?? Self.lostConnection); return }
                challengeWaiter = continuation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let self, let waiter = self.challengeWaiter else { return }
                    self.challengeWaiter = nil
                    waiter.resume(throwing: Self.noAnswer)
                    self.channel.close()
                }
            }
        }
        channel.send(.auth(identity: identity, proof: DeviceAuth.proof(key: key, nonce: nonce, identity: identity)))
    }

    /// Sends a command and returns the Mac's result, including a `.failure` result. Throws only when
    /// the connection is lost or the Mac doesn't answer in time.
    func request(_ command: RemoteCommand, timeout: Duration = RemoteLimits.requestTimeout) async throws -> RemoteResult {
        let request = RemoteRequest(command: command)
        if let size = try? ChannelFrame.message(.request(request)).encoded().count, size > RemoteLimits.maxMessageSize {
            throw Self.tooLarge
        }
        return try await withCheckedThrowingContinuation { continuation in
            if isClosed { continuation.resume(throwing: connectionFailure ?? Self.lostConnection); return }
            pending[request.id] = continuation
            channel.send(.message(.request(request)))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, let waiter = self.pending.removeValue(forKey: request.id) else { return }
                waiter.resume(throwing: Self.noAnswer)
            }
        }
    }

    func close() { channel.close() }

    // MARK: -

    private func received(_ frame: ChannelFrame) {
        switch frame {
        case .challenge(let nonce):
            guard receivedNonce == nil else { return }
            receivedNonce = nonce
            if let waiter = challengeWaiter {
                challengeWaiter = nil
                waiter.resume(returning: nonce)
            }
        case .message(.response(let response)):
            if response.id == RemoteLimits.connectionResponseID, case .failure(let failure) = response.result {
                connectionFailure = failure
                failAll(failure)
            } else if let waiter = pending.removeValue(forKey: response.id) {
                waiter.resume(returning: response.result)
            }
        case .message(.state(let state)):
            onState?(state)
        case .message(.request), .auth:
            break // The Mac never asks the phone anything.
        }
    }

    private func failAll(_ error: Error) {
        if let waiter = challengeWaiter {
            challengeWaiter = nil
            waiter.resume(throwing: error)
        }
        let waiters = pending
        pending = [:]
        for waiter in waiters.values { waiter.resume(throwing: error) }
    }

    private func closed(_ error: Error?) {
        guard !isClosed else { return }
        isClosed = true
        failAll(connectionFailure ?? Self.lostConnection)
        let onClose = self.onClose
        self.onClose = nil
        onClose?(connectionFailure ?? error)
    }
}
