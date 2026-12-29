import Campfire

/// 21 against the house. The host is the dealer and the only one holding the
/// deck; players see each card as it's dealt.
enum TwentyOne: Game {
    static let service = "twentyone"
    static let linkScheme = "twentyone"

    struct Card: Codable, Hashable, Sendable {
        var rank: Int   // 1 (ace) through 13 (king)
        var suit: Int   // 0...3

        var label: String { ["A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"][rank - 1] }
        var symbol: String { ["♠", "♥", "♦", "♣"][suit] }
        var isRed: Bool { suit == 1 || suit == 2 }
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
        var round = 0

        func seat(_ id: String) -> Seat? { seats.first { $0.id == id } }
        var waitingOn: [Seat] { seats.filter { $0.inRound && !$0.stood } }
    }

    enum Action: Codable, Sendable {
        case sit(name: String)
        case hit
        case stand
    }

    enum Event: Codable, Sendable {
        case sat(id: String, name: String)
        case roundStarted
        /// `to` is a seat id, or nil for the dealer.
        case dealt(to: String?, Card)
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
        case .roundStarted:
            state.phase = .playing
            state.round += 1
            state.dealer = []
            for i in state.seats.indices {
                state.seats[i].hand = []
                state.seats[i].stood = false
                state.seats[i].inRound = true
            }
        case let .dealt(nil, card):
            state.dealer.append(card)
        case let .dealt(id?, card):
            guard let i = state.seats.firstIndex(where: { $0.id == id }) else { return }
            state.seats[i].hand.append(card)
            if total(state.seats[i].hand) >= 21 { state.seats[i].stood = true }
        case let .stood(id):
            guard let i = state.seats.firstIndex(where: { $0.id == id }) else { return }
            state.seats[i].stood = true
        case .roundOver:
            state.phase = .done
        }
    }

    /// Best total, counting one ace as 11 when that doesn't bust.
    static func total(_ hand: [Card]) -> Int {
        let hard = hand.reduce(0) { $0 + min($1.rank, 10) }
        return hand.contains { $0.rank == 1 } && hard + 10 <= 21 ? hard + 10 : hard
    }

    enum Outcome: String {
        case win = "Win", lose = "Lose", push = "Push", blackjack = "21!"
    }

    static func outcome(_ hand: [Card], dealer: [Card]) -> Outcome {
        let mine = total(hand), theirs = total(dealer)
        if mine > 21 { return .lose }
        if mine == 21 && hand.count == 2 && !(theirs == 21 && dealer.count == 2) { return .blackjack }
        if theirs > 21 || mine > theirs { return .win }
        return mine == theirs ? .push : .lose
    }
}

/// The house: owns the deck and decides what every action does. Lives only on the host.
@MainActor
final class House {
    private var deck: [TwentyOne.Card] = []

    func rules(_ player: PlayerID, _ action: TwentyOne.Action, _ state: TwentyOne.State)
        -> Result<[TwentyOne.Event], GameHost<TwentyOne>.Rejection> {
        let id = player.raw
        switch action {
        case let .sit(name):
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            return .success([.sat(id: id, name: trimmed.isEmpty ? "Player" : String(trimmed.prefix(16)))])
        case .hit, .stand:
            guard state.phase == .playing, let seat = state.seat(id), seat.inRound, !seat.stood else {
                return .failure(.init("It's not your turn to play."))
            }
            let move: TwentyOne.Event = action == .hit ? .dealt(to: id, draw()) : .stood(id)
            return .success(finishing([move], on: state))
        }
    }

    /// Shuffles a fresh deck and deals two cards to every seat and one to the dealer.
    func deal(_ state: TwentyOne.State) -> [TwentyOne.Event] {
        guard state.phase != .playing, !state.seats.isEmpty else { return [] }
        deck = (0..<4).flatMap { s in (1...13).map { TwentyOne.Card(rank: $0, suit: s) } }.shuffled()
        var events: [TwentyOne.Event] = [.roundStarted]
        for _ in 0..<2 {
            events += state.seats.map { .dealt(to: $0.id, draw()) }
        }
        events.append(.dealt(to: nil, draw()))
        return finishing(events, on: state)
    }

    /// Stands a player who left mid-round, so the table isn't stuck waiting on them.
    func left(_ player: PlayerID, _ state: TwentyOne.State) -> [TwentyOne.Event] {
        guard state.phase == .playing, let seat = state.seat(player.raw), seat.inRound, !seat.stood else { return [] }
        return finishing([.stood(seat.id)], on: state)
    }

    /// Adds the dealer's play once nobody is left to act.
    private func finishing(_ events: [TwentyOne.Event], on state: TwentyOne.State) -> [TwentyOne.Event] {
        var after = state
        events.forEach { TwentyOne.apply($0, to: &after) }
        guard after.phase == .playing, after.waitingOn.isEmpty else { return events }
        var out = events
        while TwentyOne.total(after.dealer) < 17 {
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

extension TwentyOne.Action: Equatable {}
