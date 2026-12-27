import Foundation

/// Where a channel is in its life. Transport-neutral, so a local connection,
/// a relayed one and a peer-to-peer one all look the same to callers.
public enum ChannelState: Equatable, Sendable {
    case connecting
    /// The other end is there; messages sent now get delivered.
    case ready
    /// Not through yet, or the other end went away. May recover on its own.
    case waiting(String)
    case failed(String)
    case cancelled
}

/// A two-way pipe for whole messages. Callbacks arrive on the main actor.
@MainActor
public protocol Channel: AnyObject {
    var onMessage: (@MainActor (Data) -> Void)? { get set }
    var onState: (@MainActor (ChannelState) -> Void)? { get set }
    var isReady: Bool { get }
    func start()
    func cancel()
    /// Sends one message. Dropped if the channel isn't up.
    func send(_ message: Data)
}

/// Two channels wired to each other in memory. For tests, and for a host that
/// also plays on the same device.
@MainActor
public final class MemoryChannel: Channel {
    public var onMessage: (@MainActor (Data) -> Void)?
    public var onState: (@MainActor (ChannelState) -> Void)?
    public private(set) var isReady = false
    private weak var other: MemoryChannel?

    private init() {}

    public static func pair() -> (MemoryChannel, MemoryChannel) {
        let a = MemoryChannel(), b = MemoryChannel()
        a.other = b
        b.other = a
        return (a, b)
    }

    public func start() {
        isReady = true
        onState?(.ready)
    }

    public func cancel() {
        isReady = false
        onState?(.cancelled)
        if let other, other.isReady {
            other.isReady = false
            other.onState?(.waiting("The other end left."))
        }
    }

    public func send(_ message: Data) {
        guard isReady, let other, other.isReady else { return }
        other.onMessage?(message)
    }
}
