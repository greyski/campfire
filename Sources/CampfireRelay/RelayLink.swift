import Foundation

/// One end of a sealed host-player conversation through the relay: replay-safe
/// sealing plus splitting into pieces. Host and player both use it, so the two
/// sides can't drift apart.
@MainActor
struct RelayLink {
    private var session: RelaySession
    private var pieces = Reassembler()
    private(set) var isReady = false

    init(keys: RelayKeys, role: RelayRole) {
        session = RelaySession(keys: keys, role: role)
    }

    enum Received {
        case message(Data)
        /// The other side (re)announced itself; callers should treat the link as freshly ready.
        case ready
    }

    /// Pieces of a fresh hello to send; the link isn't ready until the other side answers.
    mutating func restart() -> [Data] {
        isReady = false
        pieces.clear()
        guard let hello = try? session.restart() else { return [] }
        return Reassembler.pieces(of: hello)
    }

    mutating func leave() {
        isReady = false
        pieces.clear()
        session.leave()
    }

    /// Pieces of one sealed message, or nothing if the link isn't ready.
    mutating func seal(_ message: Data) -> [Data] {
        guard isReady, let sealed = try? session.seal(message) else { return [] }
        return Reassembler.pieces(of: sealed)
    }

    /// Takes one piece from the relay. `reply` holds pieces to send straight back (a hello answer).
    mutating func receive(_ piece: Data) -> (Received?, reply: [Data]) {
        guard let whole = pieces.add(piece) else { return (nil, []) }
        switch try? session.open(whole) {
        case let .message(payload)?:
            return (.message(payload), [])
        case let .peer(changed, answer)?:
            let reply = answer.map { Reassembler.pieces(of: $0) } ?? []
            guard changed else { return (nil, reply) }
            isReady = true
            return (.ready, reply)
        case nil:
            return (nil, [])
        }
    }
}
