import CampfireCore
import Foundation

/// A player's channel to the host through a relay. Ready once the host is in the
/// room and the two have swapped session nonces; reported ready again if the
/// host restarts, so the player says hello again and catches up.
@MainActor
public final class RelayChannel: Channel {
    public var onMessage: (@MainActor (Data) -> Void)?
    public var onState: (@MainActor (ChannelState) -> Void)?
    public var isReady: Bool { link.isReady }

    private let socket: RelaySocket
    private var link: RelayLink

    /// Only the room code matters here: the relay room comes from the code, so
    /// players far away can join without knowing the room's name.
    public static func dial(_ room: Room, relay: URL = defaultRelay) -> RelayChannel {
        RelayChannel(keys: RelayKeys(room), relay: relay)
    }

    init(keys: RelayKeys, relay: URL) {
        socket = RelaySocket(relay: relay, room: keys.room, role: .player)
        link = RelayLink(keys: keys, role: .player)
        socket.onEvent = { [weak self] in self?.handle($0) }
    }

    public func start() {
        onState?(.connecting)
        socket.start()
    }

    public func cancel() {
        socket.stop()
        link.leave()
        onState?(.cancelled)
    }

    public func send(_ message: Data) {
        link.seal(message).forEach(socket.send)
    }

    private func handle(_ event: RelaySocket.Event) {
        switch event {
        case .connected:
            break
        case .note(let note) where note["host"] == "up":
            link.restart().forEach(socket.send)
        case .note(let note) where note["host"] == "down":
            link.leave()
            onState?(.waiting("The host left."))
        case .note:
            break
        case .data(let piece):
            let (got, reply) = link.receive(piece)
            reply.forEach(socket.send)
            switch got {
            case .message(let m)?: onMessage?(m)
            case .ready?: onState?(.ready)
            case nil: break
            }
        case .down(let why):
            link.leave()
            onState?(.waiting(why))
        case .closed(let why):
            link.leave()
            onState?(.failed(why))
        }
    }
}
