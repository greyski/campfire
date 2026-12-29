import CampfireCore
import CryptoKit
import Foundation

/// The shared relay. Anyone can run their own; see relay/README.md.
public let defaultRelay = URL(string: "wss://campfire.kingween.com")!

public enum RelayRole: String, Sendable {
    case host, player
    var other: RelayRole { self == .host ? .player : .host }
}

/// Keys for a room on a relay that can't read what it carries. All of them come
/// from the room key through HKDF: a room id the relay sees, and one sealing key
/// per direction so a frame can't be bounced back to its sender.
struct RelayKeys: Sendable {
    /// Hex SHA-256 of a derived secret. Safe to show the relay: it can't be
    /// turned back into the room code or the keys.
    let room: String
    private let hostToPlayer: SymmetricKey
    private let playerToHost: SymmetricKey

    init(_ room: Room) {
        func derive(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: room.key, salt: Data("campfire.relay.v1".utf8),
                                   info: Data(label.utf8), outputByteCount: 32)
        }
        let secret = derive("room").withUnsafeBytes { Data($0) }
        self.room = SHA256.hash(data: secret).map { String(format: "%02x", $0) }.joined()
        hostToPlayer = derive("host to player")
        playerToHost = derive("player to host")
    }

    private func key(from role: RelayRole) -> SymmetricKey {
        role == .host ? hostToPlayer : playerToHost
    }

    /// AES-GCM over the payload, authenticating `context` alongside it.
    func seal(_ payload: Data, from role: RelayRole, context: Data) throws -> Data {
        try AES.GCM.seal(payload, using: key(from: role), authenticating: context).combined!
    }

    /// Opens a frame the other role sealed. Throws if it was tampered with,
    /// sealed for the other direction, or sealed with a different `context`.
    func open(_ frame: Data, as role: RelayRole, context: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: frame), using: key(from: role.other), authenticating: context)
    }
}

/// Replay protection for one host-player link, in constant memory and without clocks.
///
/// Each side picks a fresh random nonce whenever the other (re)appears and
/// announces it in a sealed hello. Every message then authenticates the
/// receiver's current nonce and a counter that only goes up, so a frame can't
/// be accepted twice or carried over from an earlier session.
struct RelaySession: Sendable {
    enum Inbound: Equatable, Sendable {
        /// The other side announced its nonce. `changed` means it's new; `answer` goes back to it.
        case peer(changed: Bool, answer: Data?)
        case message(Data)
    }

    private enum Kind: UInt8 { case hello = 0, message = 1 }

    let keys: RelayKeys
    let role: RelayRole
    private var local = RelaySession.nonce()
    /// The other side's nonce; messages can go out once it's known.
    private(set) var peer: Data?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(keys: RelayKeys, role: RelayRole) {
        self.keys = keys
        self.role = role
    }

    /// Starts over with a fresh nonce and returns the hello announcing it.
    mutating func restart() throws -> Data {
        rekey()
        peer = nil
        return try hello(reply: false)
    }

    mutating func leave() { peer = nil }

    mutating func seal(_ payload: Data) throws -> Data {
        guard let peer else { throw CryptoKitError.authenticationFailure }
        sent += 1
        let count = Self.bytes(sent)
        let kind = Data([Kind.message.rawValue])
        return kind + count + (try keys.seal(payload, from: role, context: kind + peer + count))
    }

    mutating func open(_ frame: Data) throws -> Inbound {
        guard let first = frame.first, let kind = Kind(rawValue: first) else { throw CryptoKitError.authenticationFailure }
        let body = Data(frame.dropFirst())
        switch kind {
        case .hello:
            let plain = try keys.open(body, as: role, context: Data([first]))
            guard plain.count == 17 else { throw CryptoKitError.authenticationFailure }
            let reply = plain[plain.startIndex] == 1
            let nonce = Data(plain.dropFirst())
            // A fresh hello may come from a restarted sender whose counter began
            // again, so start over unless nothing was accepted under this nonce yet.
            if !reply && received > 0 { rekey() }
            let changed = nonce != peer
            peer = nonce
            return .peer(changed: changed, answer: reply ? nil : try hello(reply: true))
        case .message:
            guard body.count > 8 else { throw CryptoKitError.authenticationFailure }
            let count = body.prefix(8)
            let n = count.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard n > received else { throw CryptoKitError.authenticationFailure }
            let plain = try keys.open(Data(body.dropFirst(8)), as: role, context: Data([first]) + local + count)
            received = n
            return .message(plain)
        }
    }

    private func hello(reply: Bool) throws -> Data {
        let kind = Data([Kind.hello.rawValue])
        return kind + (try keys.seal(Data([reply ? 1 : 0]) + local, from: role, context: kind))
    }

    private mutating func rekey() {
        local = Self.nonce()
        received = 0
    }

    private static func nonce() -> Data { SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) } }

    static func bytes(_ n: UInt64) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
}
