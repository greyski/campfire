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
