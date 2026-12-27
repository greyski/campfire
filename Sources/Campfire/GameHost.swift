import CampfireCore
import Foundation

/// The authority. Holds the one true state, turns actions into events, numbers
/// them, and sends them to every connected player.
@MainActor
public final class GameHost<G: Game> {
    /// Decides what an action does. Return the events it causes, or a reason to reject it.
    public typealias Rules = @MainActor (PlayerID, G.Action, G.State) -> Result<[G.Event], Rejection>

    public struct Rejection: Error, Sendable {
        public var reason: String
        public init(_ reason: String) { self.reason = reason }
    }

    public private(set) var state: G.State
    /// The number of the newest event; 0 before any.
    public private(set) var seq = 0
    public var players: [PlayerID] { Array(seats.values.compactMap(\.player)) }
    public var onJoin: (@MainActor (PlayerID) -> Void)?
    public var onLeave: (@MainActor (PlayerID) -> Void)?

    private let rules: Rules
    private var seats: [ObjectIdentifier: Seat] = [:]

    private struct Seat {
        let channel: any Channel
        var player: PlayerID?
    }

    public init(state: G.State, rules: @escaping Rules) {
        self.state = state
        self.rules = rules
    }

    /// Starts listening to a new connection. Transports call this for each one.
    public func attach(_ channel: any Channel) {
        let key = ObjectIdentifier(channel)
        seats[key] = Seat(channel: channel)
        channel.onMessage = { [weak self] data in self?.receive(data, on: key) }
        channel.onState = { [weak self] s in
            switch s {
            case .ready, .connecting: break
            case .waiting, .failed, .cancelled: self?.detach(key)
            }
        }
        if !channel.isReady { channel.start() }
    }

    /// Applies events the host itself decides on (timers, story beats).
    public func emit(_ events: [G.Event]) {
        for e in events {
            seq += 1
            G.apply(e, to: &state)
            broadcast(.event(seq: seq, e))
        }
    }

    private func detach(_ key: ObjectIdentifier) {
        guard let seat = seats.removeValue(forKey: key) else { return }
        if let p = seat.player { onLeave?(p) }
    }

    private func receive(_ data: Data, on key: ObjectIdentifier) {
        guard let seat = seats[key],
              let msg = try? JSONDecoder().decode(Wire.ToHost<G>.self, from: data) else { return }
        switch msg {
        case let .hello(version, player, _):
            guard version == Wire.version else {
                send(.refused("Host speaks version \(Wire.version), player speaks \(version)."), to: seat.channel)
                return
            }
            // A player back on a new connection replaces their old one.
            for (k, s) in seats where k != key && s.player == player {
                seats[k]?.player = nil
                s.channel.cancel()
            }
            let rejoin = seat.player == player
            seats[key]?.player = player
            send(.snapshot(seq: seq, state: state), to: seat.channel)
            if !rejoin { onJoin?(player) }
        case .resync:
            guard seat.player != nil else { return }
            send(.snapshot(seq: seq, state: state), to: seat.channel)
        case let .action(action):
            guard let player = seat.player else { return }
            switch rules(player, action, state) {
            case let .success(events): emit(events)
            case let .failure(r): send(.rejected(r.reason), to: seat.channel)
            }
        }
    }

    private func broadcast(_ msg: Wire.ToPlayer<G>) {
        guard let data = try? JSONEncoder().encode(msg) else { return }
        for seat in seats.values where seat.player != nil { seat.channel.send(data) }
    }

    private func send(_ msg: Wire.ToPlayer<G>, to channel: any Channel) {
        guard let data = try? JSONEncoder().encode(msg) else { return }
        channel.send(data)
    }
}
