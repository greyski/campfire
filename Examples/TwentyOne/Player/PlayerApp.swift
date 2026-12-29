import Campfire
import CampfireLAN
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
    /// `-PlayerName` presets it; `-JoinRoom` with `-JoinCode` joins on launch. For scripted runs.
    var name = UserDefaults.standard.string(forKey: "PlayerName") ?? ""

    @ObservationIgnored private let service = LANService(game: TwentyOne.service)
    @ObservationIgnored private let browser: LANBrowser
    @ObservationIgnored private let player: GamePlayer<TwentyOne>

    init() {
        browser = LANBrowser(service: service)
        let id = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        player = GamePlayer(id: PlayerID(id))
        browser.onChange = { [weak self] in self?.rooms = $0 }
        browser.onProblem = { [weak self] in self?.notice = $0 }
        player.onChange = { [weak self] in self?.state = $0 }
        player.onRejected = { [weak self] in self?.notice = $0 }
        player.onLink = { [weak self] link in
            guard let self else { return }
            self.link = link
            // Sitting is safe to repeat, so do it on every (re)connect.
            if link == .online { player.send(.sit(name: name)) }
        }
        browser.start()
        let args = UserDefaults.standard
        if let room = args.string(forKey: "JoinRoom"), let code = args.string(forKey: "JoinCode"), Room.isValid(code) {
            join(Room(name: room, code: code))
        }
    }

    var me: TwentyOne.Seat? { state?.seat(player.id.raw) }

    var canPlay: Bool {
        guard let state, let me else { return false }
        return state.phase == .playing && me.inRound && !me.stood && link == .online
    }

    func join(_ room: Room) {
        self.room = room
        notice = nil
        let service = self.service
        player.connect(redialing: { LANChannel.dial(room, service: service) })
    }

    func leave() {
        player.disconnect()
        room = nil
        state = nil
    }

    func hit() { notice = nil; player.send(.hit) }
    func stand() { notice = nil; player.send(.stand) }
}
