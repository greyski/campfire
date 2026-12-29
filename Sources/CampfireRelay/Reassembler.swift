import Foundation

/// Splits messages into pieces small enough for the relay and puts them back
/// together, holding only a few partial messages at once.
///
/// Each piece is a flag byte (1 if more follow), an 8-byte message id, and data.
struct Reassembler {
    static let chunk = 256 << 10

    let maxPartial: Int
    let maxBuffered: Int
    let maxMessage: Int
    private var partial: [UInt64: Data] = [:]
    /// Ids in `partial`, oldest first.
    private var order: [UInt64] = []
    private(set) var buffered = 0

    init(maxPartial: Int = 4, maxBuffered: Int = 64 << 20, maxMessage: Int = 32 << 20) {
        self.maxPartial = maxPartial
        self.maxBuffered = maxBuffered
        self.maxMessage = maxMessage
    }

    var pending: Int { partial.count }

    static func pieces(of message: Data, chunk: Int = Reassembler.chunk) -> [Data] {
        let id = RelaySession.bytes(UInt64.random(in: .min ... .max))
        var out: [Data] = []
        var at = message.startIndex
        repeat {
            let end = min(at + chunk, message.endIndex)
            out.append(Data([end < message.endIndex ? 1 : 0]) + id + message[at..<end])
            at = end
        } while at < message.endIndex
        return out
    }

    /// Adds one piece; returns the whole message once its last piece is in.
    /// Messages over `maxMessage` are dropped, and the oldest partial ones make
    /// room when too many are open or too much is buffered.
    mutating func add(_ piece: Data) -> Data? {
        guard piece.count > 9 else { return nil }
        let more = piece[piece.startIndex] & 1 == 1
        let id = piece[piece.startIndex + 1 ..< piece.startIndex + 9].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var whole = take(id) ?? Data()
        whole.append(piece[(piece.startIndex + 9)...])
        guard whole.count <= maxMessage else { return nil }
        guard more else { return whole }
        while let oldest = order.first, order.count >= maxPartial || buffered + whole.count > maxBuffered {
            _ = take(oldest)
        }
        partial[id] = whole
        order.append(id)
        buffered += whole.count
        return nil
    }

    mutating func clear() {
        partial = [:]
        order = []
        buffered = 0
    }

    private mutating func take(_ id: UInt64) -> Data? {
        guard let d = partial.removeValue(forKey: id) else { return nil }
        order.removeAll { $0 == id }
        buffered -= d.count
        return d
    }
}
