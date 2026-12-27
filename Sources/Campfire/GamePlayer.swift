import CampfireCore
import Foundation

/// One player's copy of the game. Applies the host's events in order, and asks
/// for a fresh snapshot whenever it notices a gap.
@MainActor
public final class GamePlayer<G: Game> {
    public let id: PlayerID
    /// Nil until the first snapshot arrives.
    public private(set) var state: G.State?
    public private(set) var seq: Int?
    public var onChange: (@MainActor (G.State) -> Void)?
    public var onEvent: (@MainActor (G.Event) -> Void)?
    public var onRejected: (@MainActor (String) -> Void)?
    public var onRefused: (@MainActor (String) -> Void)?

    private var channel: (any Channel)?

    public init(id: PlayerID) { self.id = id }

    /// Uses a new connection, replacing any old one, and says hello on it.
    public func connect(_ channel: any Channel) {
        self.channel?.cancel()
        self.channel = channel
        channel.onMessage = { [weak self] data in self?.receive(data) }
        channel.onState = { [weak self, weak channel] s in
            guard let self, let channel, channel === self.channel, s == .ready else { return }
            self.send(.hello(version: Wire.version, player: self.id, lastSeq: self.seq))
        }
        if channel.isReady {
            send(.hello(version: Wire.version, player: id, lastSeq: seq))
        } else {
            channel.start()
        }
    }

    public func send(_ action: G.Action) { send(.action(action)) }

    public func disconnect() {
        channel?.cancel()
        channel = nil
    }

    private func receive(_ data: Data) {
        guard let msg = try? JSONDecoder().decode(Wire.ToPlayer<G>.self, from: data) else { return }
        switch msg {
        case let .snapshot(s, st):
            seq = s
            state = st
            onChange?(st)
        case let .event(s, e):
            guard var st = state, let have = seq else { return }
            if s <= have { return }
            guard s == have + 1 else {
                send(.resync)
                return
            }
            G.apply(e, to: &st)
            state = st
            seq = s
            onEvent?(e)
            onChange?(st)
        case let .rejected(r): onRejected?(r)
        case let .refused(r): onRefused?(r)
        }
    }

    private func send(_ msg: Wire.ToHost<G>) {
        guard let data = try? JSONEncoder().encode(msg) else { return }
        channel?.send(data)
    }
}
