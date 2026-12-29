import CampfireCore
import Foundation

/// Runs on the host. Holds the room on a relay and hands each player who joins
/// to `onChannel`, usually `GameHost.attach`, just like `LANListener`.
@MainActor
public final class RelayHost {
    public enum State: Equatable, Sendable {
        case connecting
        case online
        /// Lost the relay; reconnecting.
        case offline(String)
        /// Gave up, for example because another host took the room.
        case failed(String)
        case stopped
    }

    public private(set) var state: State = .stopped
    public var onChannel: (@MainActor (any Channel) -> Void)?
    public var onState: (@MainActor (State) -> Void)?

    private let keys: RelayKeys
    private let socket: RelaySocket
    private var peers: [Data: Peer] = [:]

    public init(room: Room, relay: URL = defaultRelay) {
        keys = RelayKeys(room)
        socket = RelaySocket(relay: relay, room: keys.room, role: .host)
        socket.onEvent = { [weak self] in self?.handle($0) }
    }

    public func start() {
        set(.connecting)
        socket.start()
    }

    public func stop() {
        socket.stop()
        dropAll("The host closed the room.")
        set(.stopped)
    }

    fileprivate func transmit(_ pieces: [Data], to id: Data) {
        for p in pieces { socket.send(id + p) }
    }

    fileprivate func forget(_ peer: Peer) {
        if peers[peer.id] === peer { peers[peer.id] = nil }
    }

    private func handle(_ event: RelaySocket.Event) {
        switch event {
        case .connected:
            set(.online)
        case .note(let note):
            if let id = note["join"].flatMap(Self.id) {
                peers[id]?.gone("Replaced.")
                let peer = Peer(id: id, keys: keys, host: self)
                peers[id] = peer
                onChannel?(peer)
                peer.hello()
            } else if let id = note["leave"].flatMap(Self.id) {
                peers.removeValue(forKey: id)?.gone("The player left.")
            }
        case .data(let frame):
            guard frame.count > 4 else { return }
            peers[frame.prefix(4)]?.receive(Data(frame.dropFirst(4)))
        case .down(let why):
            dropAll(why)
            set(.offline(why))
        case .closed(let why):
            dropAll(why)
            set(.failed(why))
        }
    }

    private func dropAll(_ why: String) {
        let all = peers.values
        peers = [:]
        all.forEach { $0.gone(why) }
    }

    private func set(_ s: State) {
        guard s != state else { return }
        state = s
        onState?(s)
    }

    /// A relay player id: 4 bytes, sent as 8 hex characters.
    private static func id(_ hex: String) -> Data? {
        guard hex.count == 8, let n = UInt32(hex, radix: 16) else { return nil }
        return withUnsafeBytes(of: n.bigEndian) { Data($0) }
    }
}

/// One player, as the host sees them through the relay.
@MainActor
private final class Peer: Channel {
    var onMessage: (@MainActor (Data) -> Void)?
    var onState: (@MainActor (ChannelState) -> Void)?
    var isReady: Bool { link.isReady }

    let id: Data
    private var link: RelayLink
    private weak var host: RelayHost?

    init(id: Data, keys: RelayKeys, host: RelayHost) {
        self.id = id
        self.host = host
        link = RelayLink(keys: keys, role: .host)
    }

    /// Already running once the relay announces the player.
    func start() {}

    func cancel() {
        host?.forget(self)
        link.leave()
        onState?(.cancelled)
    }

    func send(_ message: Data) {
        host?.transmit(link.seal(message), to: id)
    }

    func hello() {
        host?.transmit(link.restart(), to: id)
    }

    func receive(_ piece: Data) {
        let (got, reply) = link.receive(piece)
        host?.transmit(reply, to: id)
        switch got {
        case .message(let m)?: onMessage?(m)
        case .ready?: onState?(.ready)
        case nil: break
        }
    }

    func gone(_ why: String) {
        link.leave()
        onState?(.waiting(why))
    }
}
