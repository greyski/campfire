import Campfire
import CampfireLAN
import CampfireRelay
import SwiftUI

@main
struct HostApp: App {
    @State private var table = HostTable()

    var body: some Scene {
        Window("21 Host", id: "host") {
            HostView(table: table)
                .frame(minWidth: 560, minHeight: 520)
                .onAppear { table.open() }
        }
        .windowResizability(.contentMinSize)
    }
}

/// The dealer's side: hosts the room and runs the house.
@MainActor @Observable
final class HostTable {
    let room: Room
    private(set) var state = TwentyOne.State()
    private(set) var connected: Set<String> = []
    private(set) var listening = "Starting…"
    private(set) var relayStatus: String?
    /// Deals the next round a few seconds after the last one ends. `-AutoDeal YES` turns it on at launch.
    var autoDeal = UserDefaults.standard.bool(forKey: "AutoDeal") {
        didSet { scheduleDeal() }
    }

    @ObservationIgnored private let house = House()
    @ObservationIgnored private var host: GameHost<TwentyOne>!
    @ObservationIgnored private var listener: LANListener!
    @ObservationIgnored private var relayHost: RelayHost?
    @ObservationIgnored private var nextDeal: Task<Void, Never>?

    /// `-RoomName` and `-RoomCode` launch arguments fix the room, for scripted runs.
    init() {
        let args = UserDefaults.standard
        let name = args.string(forKey: "RoomName") ?? "21 Table"
        room = args.string(forKey: "RoomCode").flatMap { Room.isValid($0) ? Room(name: name, code: $0) : nil }
            ?? .fresh(name: name)
        let house = self.house
        host = GameHost(state: state) { house.rules($0, $1, $2) }
    }

    func open() {
        guard listener == nil else { return }
        host.onChange = { [weak self] in
            self?.state = $0
            self?.scheduleDeal()
        }
        host.onJoin = { [weak self] in
            self?.connected.insert($0.raw)
            self?.scheduleDeal()
        }
        host.onLeave = { [weak self] p in
            guard let self else { return }
            connected.remove(p.raw)
            host.emit(house.left(p, host.state))
        }
        listener = LANListener(room: room, service: LANService(game: TwentyOne.service))
        listener.onChannel = { [weak self] in self?.host.attach($0) }
        listener.onState = { [weak self] s in
            self?.listening = switch s {
            case .starting: "Starting…"
            case .ready: "Open on this Wi-Fi"
            case let .failed(why): "Can't host: \(why)"
            case .stopped: "Closed"
            }
        }
        listener.start()
        if let relay = TwentyOne.relay { openRelay(relay) }
    }

    private func openRelay(_ relay: URL) {
        let r = RelayHost(room: room, relay: relay)
        r.onChannel = { [weak self] in self?.host.attach($0) }
        r.onState = { [weak self] s in
            self?.relayStatus = switch s {
            case .connecting: "Relay: connecting…"
            case .online: "Relay: open to players anywhere"
            case let .offline(why): "Relay: reconnecting (\(why))"
            case let .failed(why): "Relay: \(why)"
            case .stopped: nil
            }
        }
        r.start()
        relayHost = r
    }

    var canDeal: Bool { state.phase != .playing && state.seats.contains { connected.contains($0.id) } }

    func deal() {
        nextDeal?.cancel()
        host.emit(house.deal(host.state, connected: host.players))
    }

    private func scheduleDeal() {
        nextDeal?.cancel()
        guard autoDeal, canDeal else { return }
        nextDeal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled, autoDeal, canDeal else { return }
            deal()
        }
    }
}
