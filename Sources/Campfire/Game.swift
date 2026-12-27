import Foundation

/// Identifies one player across reconnects. Pick something stable on the device.
public struct PlayerID: Hashable, Codable, Sendable, CustomStringConvertible {
    public var raw: String
    public init(_ raw: String) { self.raw = raw }
    public var description: String { raw }
}

/// What a game tells Campfire about itself. Players send `Action`s; the host
/// decides which `Event`s they cause; everyone applies events to their `State`.
/// `apply` must be deterministic so every copy of the state stays identical.
public protocol Game {
    associatedtype Action: Codable & Sendable
    associatedtype Event: Codable & Sendable
    associatedtype State: Codable & Sendable

    static func apply(_ event: Event, to state: inout State)
}

/// The messages on the wire. One JSON message per frame.
public enum Wire {
    /// Bumped whenever hosts and players would stop understanding each other.
    public static let version = 1

    public enum ToHost<G: Game>: Codable, Sendable {
        /// First message on every connection. `lastSeq` is the newest event
        /// the player already has, or nil for a fresh join.
        case hello(version: Int, player: PlayerID, lastSeq: Int?)
        case action(G.Action)
        /// The player missed events; send a fresh snapshot.
        case resync
    }

    public enum ToPlayer<G: Game>: Codable, Sendable {
        /// The whole state as of event `seq`.
        case snapshot(seq: Int, state: G.State)
        case event(seq: Int, G.Event)
        /// The host turned down the player's last action.
        case rejected(String)
        /// The host can't talk to this player (for example, a version mismatch).
        case refused(String)
    }
}
