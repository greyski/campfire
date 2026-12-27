import CryptoKit
import Foundation

/// A game room: the name players see, and the short code they type (or scan)
/// to get in. Every transport derives its encryption key from the code, so a
/// device without the code can't join or read anything.
///
/// The code is short so people can type it. That's fine for a living room, but
/// it's guessable offline by someone recording the traffic, so don't send
/// anything through a room that matters beyond the game.
public struct Room: Codable, Hashable, Sendable {
    /// Letters and digits that can't be confused for one another when read aloud or typed.
    public static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    public static let codeLength = 6

    public var name: String
    public var code: String

    public init(name: String, code: String) {
        self.name = name
        self.code = Room.normalize(code)
    }

    public static func fresh(name: String) -> Room {
        var rng = SystemRandomNumberGenerator()
        let code = String((0..<codeLength).map { _ in alphabet.randomElement(using: &rng)! })
        return Room(name: name, code: code)
    }

    /// Uppercased, with spaces and dashes removed, so "abc-123" and "ABC123" match.
    public static func normalize(_ code: String) -> String {
        code.uppercased().filter { $0 != " " && $0 != "-" }
    }

    /// Whether a typed code has the right length and only allowed characters.
    public static func isValid(_ code: String) -> Bool {
        let c = normalize(code)
        return c.count == codeLength && c.allSatisfy(alphabet.contains)
    }

    /// The 256-bit key every transport uses for this room.
    public var key: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(code.utf8)),
                               salt: Data("campfire.room".utf8), info: Data("key".utf8), outputByteCount: 32)
    }

    /// A link for a QR code: `<scheme>://join?n=<name>&c=<code>`.
    public func link(scheme: String) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "join"
        c.queryItems = [URLQueryItem(name: "n", value: name), URLQueryItem(name: "c", value: code)]
        return c.url!
    }

    public init?(link: URL) {
        guard link.host == "join",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let n = items.first(where: { $0.name == "n" })?.value, !n.isEmpty,
              let c = items.first(where: { $0.name == "c" })?.value, Room.isValid(c)
        else { return nil }
        self.init(name: n, code: c)
    }
}
