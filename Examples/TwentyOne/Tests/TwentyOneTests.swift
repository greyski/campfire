import Campfire
import Testing

private typealias Card = TwentyOne.Card

/// Cards by rank, all spades; suits don't matter to the rules.
private func cards(_ ranks: Int...) -> [Card] { ranks.map { Card(rank: $0, suit: 0) } }

/// A host whose deck deals `order` first, plus one player per name, all over memory channels.
@MainActor
private struct Table {
    let host: GameHost<TwentyOne>
    let house: House
    let players: [GamePlayer<TwentyOne>]

    init(_ names: [String], order: [Card] = []) {
        let house = House(shuffle: { order.isEmpty ? $0.shuffled() : $0.shuffled() + order.reversed() })
        let host = GameHost<TwentyOne>(state: .init()) { house.rules($0, $1, $2) }
        players = names.map { name in
            let (a, b) = MemoryChannel.pair()
            a.start()
            host.attach(a)
            let p = GamePlayer<TwentyOne>(id: PlayerID(name))
            p.connect(b)
            p.send(.sit(name: name))
            return p
        }
        self.host = host
        self.house = house
    }

    func deal() { host.emit(house.deal(host.state, connected: host.players)) }
    var dealer: [Card] { host.state.dealer }
    func hand(_ i: Int) -> [Card] { host.state.seats[i].hand }
}

@MainActor
@Suite struct DealerTests {
    // Deal order: a card per player, dealer up, a card per player, hole card, then hits.

    @Test func holeCardStaysOnTheHostUntilRevealed() {
        let t = Table(["a"], order: cards(10, 9, 7, 8))   // a: 10 7, dealer: 9 + hole 8
        t.deal()
        let seen = t.players[0].state!
        #expect(seen.dealer == cards(9))
        #expect(seen.holeCard)
        t.players[0].send(.stand)
        #expect(t.players[0].state!.dealer == cards(9, 8))
        #expect(!t.players[0].state!.holeCard)
        #expect(t.host.state.phase == .done)
    }

    @Test func peekEndsTheHandOnDealerBlackjack() {
        let t = Table(["a"], order: cards(10, 1, 9, 13))  // dealer: A + K
        t.deal()
        #expect(t.host.state.phase == .done)
        #expect(TwentyOne.isBlackjack(t.dealer))
        #expect(TwentyOne.outcome(t.hand(0), dealer: t.dealer) == .lose)
    }

    @Test func dealerDrawsTo17() {
        let t = Table(["a"], order: cards(10, 6, 8, 5, 2, 3))  // dealer 6+5, draws 2 and 3 to 16, then keeps going
        t.deal()
        t.players[0].send(.stand)
        #expect(TwentyOne.total(t.dealer) >= 17)
        #expect(t.dealer.prefix(4) == cards(6, 5, 2, 3)[...])
    }

    @Test func dealerStandsOnSoft17() {
        let t = Table(["a"], order: cards(10, 1, 9, 6))  // dealer A + 6 = soft 17
        t.deal()
        t.players[0].send(.stand)
        #expect(t.dealer == cards(1, 6))
        #expect(TwentyOne.outcome(t.hand(0), dealer: t.dealer) == .win)
    }

    @Test func dealerDoesNotDrawWhenEveryoneBusts() {
        let t = Table(["a"], order: cards(10, 5, 6, 2, 9))  // a: 10 6, hits 9 → 25
        t.deal()
        t.players[0].send(.hit)
        #expect(t.host.state.phase == .done)
        #expect(t.dealer == cards(5, 2))
    }

    @Test func blackjackAgainstDealerBlackjackPushes() {
        #expect(TwentyOne.outcome(cards(1, 13), dealer: cards(10, 1)) == .push)
        #expect(TwentyOne.outcome(cards(1, 13), dealer: cards(10, 9)) == .blackjack)
        #expect(TwentyOne.outcome(cards(10, 5, 6), dealer: cards(10, 1)) == .lose)
    }

    @Test func statusText() {
        var s = TwentyOne.State()
        s.phase = .done
        s.dealer = cards(10, 8)
        let seat = { (hand: [Card]) in TwentyOne.Seat(id: "a", name: "a", hand: hand, stood: true, inRound: true) }
        #expect(TwentyOne.status(of: seat(cards(10, 6, 9)), in: s) == "Bust")
        #expect(TwentyOne.status(of: seat(cards(10, 9)), in: s) == "Win")
        #expect(TwentyOne.status(of: seat(cards(10, 8)), in: s) == "Push")
        #expect(TwentyOne.totalLabel(cards(1, 7)) == "soft 18")
        #expect(TwentyOne.totalLabel(cards(1, 7, 10)) == "18")
        #expect(TwentyOne.totalLabel(cards(1, 10)) == "21")
    }

    @Test func disconnectedSeatsSitOut() {
        let t = Table(["a", "b"])
        t.players[1].disconnect()
        t.deal()
        #expect(t.host.state.seats.first { $0.id == "a" }?.inRound == true)
        #expect(t.host.state.seats.first { $0.id == "b" }?.inRound == false)
    }

    @Test func basicStrategy() {
        #expect(TwentyOne.shouldHit(cards(10, 6), dealerUp: Card(rank: 10, suit: 0)))
        #expect(!TwentyOne.shouldHit(cards(10, 6), dealerUp: Card(rank: 6, suit: 0)))
        #expect(!TwentyOne.shouldHit(cards(10, 2), dealerUp: Card(rank: 4, suit: 0)))
        #expect(TwentyOne.shouldHit(cards(1, 7), dealerUp: Card(rank: 9, suit: 0)))
        #expect(!TwentyOne.shouldHit(cards(1, 7), dealerUp: Card(rank: 8, suit: 0)))
        #expect(!TwentyOne.shouldHit(cards(10, 7), dealerUp: Card(rank: 1, suit: 0)))
    }

    /// Bots play many shuffled rounds; every round must finish with all copies in sync.
    @Test func manyRoundsStayInSync() {
        let t = Table(["a", "b", "c"])
        for _ in 0..<300 {
            t.deal()
            #expect(t.host.state.phase == .playing || t.host.state.phase == .done)
            var guardRail = 0
            while t.host.state.phase == .playing, guardRail < 50 {
                guardRail += 1
                for p in t.players {
                    guard let me = p.state?.seat(p.id.raw), me.inRound, !me.stood,
                          let up = p.state?.dealer.first else { continue }
                    p.send(TwentyOne.shouldHit(me.hand, dealerUp: up) ? .hit : .stand)
                }
            }
            #expect(t.host.state.phase == .done)
            #expect(!t.host.state.holeCard)
            #expect(t.host.state.dealer.count >= 2)
            for p in t.players { #expect(p.state == t.host.state) }
        }
    }
}
