import Campfire
import CampfireRelay
import Foundation

/// 21 against the house, with standard dealer rules: one card up and one face
/// down, a peek for blackjack behind an ace or ten, then draw to 17 and stand
/// on all 17s. The host is the dealer and the only one holding the deck.
enum TwentyOne: Game {
    static let service = "twentyone"
    /// The relay for players off the local network: the shared one unless the
    /// `-RelayURL` launch argument names another, or `off`.
    static var relay: URL? {
        guard let arg = UserDefaults.standard.string(forKey: "RelayURL") else { return CampfireRelay.defaultRelay }
        return arg == "off" ? nil : URL(string: arg)
    }

    struct Card: Codable, Hashable, Sendable {
        var rank: Int   // 1 (ace) through 13 (king)
        var suit: Int   // 0...3

        var label: String { ["A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"][rank - 1] }
        var symbol: String { ["♠", "♥", "♦", "♣"][suit] }
        var isRed: Bool { suit == 1 || suit == 2 }
        var value: Int { min(rank, 10) }
    }

    enum Phase: String, Codable, Sendable {
        case lobby, playing, done
    }

    struct Seat: Codable, Sendable, Equatable, Identifiable {
        var id: String
        var name: String
        var hand: [Card] = []
        var stood = false
        /// Dealt into the current round. Players who sit down mid-round wait for the next.
        var inRound = false
    }

    struct State: Codable, Sendable, Equatable {
        var phase = Phase.lobby
        var seats: [Seat] = []
        var dealer: [Card] = []
        /// The dealer has a face-down card. Only the host knows what it is.
        var holeCard = false
        var round = 0

        func seat(_ id: String) -> Seat? { seats.first { $0.id == id } }
        var waitingOn: [Seat] { seats.filter { $0.inRound && !$0.stood } }
    }

    enum Action: Codable, Sendable, Equatable {
        case sit(name: String)
        case hit
        case stand
    }

    enum Event: Codable, Sendable {
        case sat(id: String, name: String)
        /// Deals in exactly these seats; everyone else sits the round out.
        case roundStarted(seats: [String])
        /// `to` is a seat id, or nil for the dealer's face-up cards.
        case dealt(to: String?, Card)
        case holeCardDealt
        case holeCardRevealed(Card)
        case stood(String)
        case roundOver
    }

    static func apply(_ event: Event, to state: inout State) {
        switch event {
        case let .sat(id, name):
            if let i = state.seats.firstIndex(where: { $0.id == id }) {
                state.seats[i].name = name
            } else {
                state.seats.append(Seat(id: id, name: name))
            }
        case let .roundStarted(ids):
            state.phase = .playing
            state.round += 1
            state.dealer = []
            state.holeCard = false
            for i in state.seats.indices {
                state.seats[i].hand = []
                state.seats[i].stood = false
                state.seats[i].inRound = ids.contains(state.seats[i].id)
            }
        case let .dealt(nil, card):
            state.dealer.append(card)
        case let .dealt(id?, card):
            guard let i = state.seats.firstIndex(where: { $0.id == id }) else { return }
            state.seats[i].hand.append(card)
            if total(state.seats[i].hand) >= 21 { state.seats[i].stood = true }
        case .holeCardDealt:
            state.holeCard = true
        case let .holeCardRevealed(card):
            state.holeCard = false
            state.dealer.insert(card, at: min(1, state.dealer.count))
        case let .stood(id):
            guard let i = state.seats.firstIndex(where: { $0.id == id }) else { return }
            state.seats[i].stood = true
        case .roundOver:
            state.phase = .done
        }
    }

    /// Best total, counting one ace as 11 when that doesn't bust.
    static func total(_ hand: [Card]) -> Int {
        let hard = hand.reduce(0) { $0 + $1.value }
        return isSoft(hand) ? hard + 10 : hard
    }

    /// An ace is counted as 11.
    static func isSoft(_ hand: [Card]) -> Bool {
        hand.contains { $0.rank == 1 } && hand.reduce(0) { $0 + $1.value } + 10 <= 21
    }

    static func isBlackjack(_ hand: [Card]) -> Bool { hand.count == 2 && total(hand) == 21 }

    enum Outcome: String {
        case win = "Win", lose = "Lose", push = "Push", blackjack = "21!"
    }

    static func outcome(_ hand: [Card], dealer: [Card]) -> Outcome {
        let mine = total(hand), theirs = total(dealer)
        if mine > 21 { return .lose }
        if isBlackjack(hand) { return isBlackjack(dealer) ? .push : .blackjack }
        if isBlackjack(dealer) { return .lose }
        if theirs > 21 || mine > theirs { return .win }
        return mine == theirs ? .push : .lose
    }

    /// "soft 18" while an ace still counts as 11, otherwise just the number.
    static func totalLabel(_ hand: [Card]) -> String {
        let t = total(hand)
        return isSoft(hand) && t < 21 ? "soft \(t)" : "\(t)"
    }

    /// Where a seat stands against the dealer: during the hand, then the result.
    static func status(of seat: Seat, in state: State) -> String? {
        guard seat.inRound else { return state.phase == .playing ? "Next hand" : nil }
        let t = total(seat.hand)
        if t > 21 { return "Bust" }
        if state.phase == .done { return outcome(seat.hand, dealer: state.dealer).rawValue }
        if isBlackjack(seat.hand) { return "21!" }
        return seat.stood ? "Stands" : "Playing"
    }

    static func dealerStatus(_ state: State) -> String? {
        let t = total(state.dealer)
        if t > 21 { return "Bust" }
        return state.phase == .done ? (isBlackjack(state.dealer) ? "21!" : "Stands") : nil
    }

    /// Basic strategy without doubling or splitting: what a careful player does
    /// given their hand and the dealer's face-up card.
    static func shouldHit(_ hand: [Card], dealerUp: Card) -> Bool {
        let t = total(hand), up = dealerUp.rank == 1 ? 11 : dealerUp.value
        if isSoft(hand) { return t <= 17 || (t == 18 && up >= 9) }
        switch t {
        case ...11: return true
        case 12: return !(4...6).contains(up)
        case 13...16: return up >= 7
        default: return false
        }
    }
}

/// The house: owns the deck and the hole card, and decides what every action
/// does. Lives only on the host; players never see the deck or the hole card.
@MainActor
final class House {
    private var deck: [TwentyOne.Card] = []
    private var hole: TwentyOne.Card?
    private let shuffle: ([TwentyOne.Card]) -> [TwentyOne.Card]

    /// `shuffle` orders a fresh deck; cards are drawn from the end. Tests stack it.
    init(shuffle: @escaping ([TwentyOne.Card]) -> [TwentyOne.Card] = { $0.shuffled() }) {
        self.shuffle = shuffle
    }

    func rules(_ player: PlayerID, _ action: TwentyOne.Action, _ state: TwentyOne.State)
        -> Result<[TwentyOne.Event], GameHost<TwentyOne>.Rejection> {
        let id = player.raw
        switch action {
        case let .sit(name):
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            return .success([.sat(id: id, name: trimmed.isEmpty ? "Player" : String(trimmed.prefix(16)))])
        case .hit, .stand:
            guard state.phase == .playing, let seat = state.seat(id), seat.inRound, !seat.stood else {
                return .failure(.init("You're not in this hand."))
            }
            let move: TwentyOne.Event = action == .hit ? .dealt(to: id, draw()) : .stood(id)
            return .success(finishing([move], on: state))
        }
    }

    /// Shuffles a fresh deck and deals in casino order: a card to each connected
    /// seat, the dealer's up card, a second card each, then the hole card.
    func deal(_ state: TwentyOne.State, connected: [PlayerID]) -> [TwentyOne.Event] {
        let ids = Set(connected.map(\.raw))
        let seats = state.seats.filter { ids.contains($0.id) }.map(\.id)
        guard state.phase != .playing, !seats.isEmpty else { return [] }
        deck = shuffle((0..<4).flatMap { s in (1...13).map { TwentyOne.Card(rank: $0, suit: s) } })
        var events: [TwentyOne.Event] = [.roundStarted(seats: seats)]
        events += seats.map { .dealt(to: $0, draw()) }
        let up = draw()
        events.append(.dealt(to: nil, up))
        events += seats.map { .dealt(to: $0, draw()) }
        events.append(.holeCardDealt)
        let hole = draw()
        self.hole = hole
        // Peek: with an ace or ten showing, a dealer blackjack ends the hand at once.
        if up.value >= 10 || up.rank == 1, TwentyOne.isBlackjack([up, hole]) {
            return events + [.holeCardRevealed(hole), .roundOver]
        }
        return finishing(events, on: state)
    }

    /// Stands a player who left mid-round, so the table isn't stuck waiting on them.
    func left(_ player: PlayerID, _ state: TwentyOne.State) -> [TwentyOne.Event] {
        guard state.phase == .playing, let seat = state.seat(player.raw), seat.inRound, !seat.stood else { return [] }
        return finishing([.stood(seat.id)], on: state)
    }

    /// Once nobody is left to act: flip the hole card, and draw to 17 unless every player busted.
    private func finishing(_ events: [TwentyOne.Event], on state: TwentyOne.State) -> [TwentyOne.Event] {
        var after = state
        events.forEach { TwentyOne.apply($0, to: &after) }
        guard after.phase == .playing, after.waitingOn.isEmpty, let hole else { return events }
        self.hole = nil
        var out = events + [.holeCardRevealed(hole)]
        TwentyOne.apply(.holeCardRevealed(hole), to: &after)
        let live = after.seats.contains { $0.inRound && TwentyOne.total($0.hand) <= 21 && !TwentyOne.isBlackjack($0.hand) }
        while live, TwentyOne.total(after.dealer) < 17 {
            let e = TwentyOne.Event.dealt(to: nil, draw())
            TwentyOne.apply(e, to: &after)
            out.append(e)
        }
        return out + [.roundOver]
    }

    private func draw() -> TwentyOne.Card {
        deck.popLast() ?? TwentyOne.Card(rank: .random(in: 1...13), suit: .random(in: 0...3))
    }
}
