import Campfire
import CampfireLAN
import CampfireRelay
import SwiftUI
import UIKit

@main
struct PlayerApp: App {
    @State private var seat = PlayerSeat()

    var body: some Scene {
        WindowGroup {
            Group {
                if seat.room == nil {
                    JoinView(seat: seat)
                } else {
                    TableView(seat: seat)
                }
            }
            .onOpenURL { url in
                if let room = Room(link: url) { seat.join(room) }
            }
        }
    }
}

/// One player's side: finds rooms, joins one, and sends moves.
@MainActor @Observable
final class PlayerSeat {
    private(set) var rooms: [String] = []
    private(set) var room: Room?
    private(set) var state: TwentyOne.State?
    private(set) var link = GamePlayer<TwentyOne>.Link.offline
    private(set) var notice: String?
    /// `-PlayerName` presets it; `-JoinCode` joins on launch, through `-JoinRoom` nearby or the relay without it. For scripted runs.
    var name = UserDefaults.standard.string(forKey: "PlayerName") ?? ""
    /// Plays basic strategy on its own, for filling a table. `-AutoPlay YES` turns it on at launch.
    var autoPlay = UserDefaults.standard.bool(forKey: "AutoPlay") {
        didSet { scheduleMove() }
    }

    @ObservationIgnored private let service = LANService(game: TwentyOne.service)
    @ObservationIgnored private let browser: LANBrowser
    @ObservationIgnored private let player: GamePlayer<TwentyOne>
    @ObservationIgnored private var nextMove: Task<Void, Never>?

    init() {
        browser = LANBrowser(service: service)
        let id = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        player = GamePlayer(id: PlayerID(id))
        browser.onChange = { [weak self] in self?.rooms = $0 }
        browser.onProblem = { [weak self] in self?.notice = $0 }
        player.onChange = { [weak self] in
            self?.state = $0
            self?.scheduleMove()
        }
        player.onRejected = { [weak self] in self?.notice = $0 }
        player.onLink = { [weak self] link in
            guard let self else { return }
            self.link = link
            // Sitting is safe to repeat, so do it on every (re)connect.
            if link == .online { player.send(.sit(name: name)) }
        }
        browser.start()
        let args = UserDefaults.standard
        if let code = args.string(forKey: "JoinCode"), Room.isValid(code) {
            join(Room(name: args.string(forKey: "JoinRoom") ?? "", code: code))
        }
    }

    var me: TwentyOne.Seat? { state?.seat(player.id.raw) }

    var canPlay: Bool {
        guard let state, let me else { return false }
        return state.phase == .playing && me.inRound && !me.stood && link == .online
    }

    var canJoinFromAnywhere: Bool { TwentyOne.relay != nil }

    /// A room with a name is nearby: try the local network first, then the relay.
    /// A room known only by its code is reached through the relay.
    func join(_ room: Room) {
        self.room = room
        notice = nil
        let service = self.service
        guard let relay = TwentyOne.relay else {
            return player.connect(redialing: { LANChannel.dial(room, service: service) })
        }
        if room.name.isEmpty {
            player.connect(redialing: { RelayChannel.dial(room, relay: relay) })
        } else {
            player.connect(redialing: {
                FallbackChannel([{ LANChannel.dial(room, service: service) }, { RelayChannel.dial(room, relay: relay) }])
            })
        }
    }

    func leave() {
        player.disconnect()
        room = nil
        state = nil
    }

    func hit() { notice = nil; player.send(.hit) }
    func stand() { notice = nil; player.send(.stand) }

    /// Thinks for a moment like a person would, then hits or stands by basic strategy.
    private func scheduleMove() {
        nextMove?.cancel()
        guard autoPlay, canPlay else { return }
        nextMove = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(.random(in: 900...1800)))
            guard let self, !Task.isCancelled, autoPlay, canPlay,
                  let me, let up = state?.dealer.first else { return }
            TwentyOne.shouldHit(me.hand, dealerUp: up) ? hit() : stand()
        }
    }
}
