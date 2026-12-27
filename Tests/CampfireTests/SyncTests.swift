import Campfire
import Foundation
import Testing

/// A tiny game: players add to a shared counter; the host refuses negatives.
enum Counter: Game {
    struct State: Codable, Sendable, Equatable {
        var total = 0
        var log: [String] = []
    }
    enum Action: Codable, Sendable { case add(Int) }
    enum Event: Codable, Sendable { case added(Int, by: String) }

    static func apply(_ event: Event, to state: inout State) {
        switch event {
        case let .added(n, by):
            state.total += n
            state.log.append("\(by)+\(n)")
        }
    }
}

@MainActor
func makeHost() -> GameHost<Counter> {
    GameHost(state: .init()) { player, action, _ in
        switch action {
        case let .add(n) where n < 0: .failure(.init("No negatives."))
        case let .add(n): .success([.added(n, by: player.raw)])
        }
    }
}

@MainActor
func join(_ host: GameHost<Counter>, _ name: String) -> (GamePlayer<Counter>, MemoryChannel) {
    let (hostSide, playerSide) = MemoryChannel.pair()
    hostSide.start()
    host.attach(hostSide)
    let p = GamePlayer<Counter>(id: PlayerID(name))
    p.connect(playerSide)
    return (p, playerSide)
}

@MainActor
@Suite struct SyncTests {
    @Test func everyoneSeesTheSameState() {
        let host = makeHost()
        let (a, _) = join(host, "a")
        let (b, _) = join(host, "b")
        a.send(.add(2))
        b.send(.add(3))
        a.send(.add(5))
        #expect(host.state.total == 10)
        #expect(a.state == host.state)
        #expect(b.state == host.state)
        #expect(a.seq == 3 && b.seq == 3)
    }

    @Test func lateJoinerGetsASnapshot() {
        let host = makeHost()
        let (a, _) = join(host, "a")
        a.send(.add(4))
        let (c, _) = join(host, "c")
        #expect(c.state == host.state)
        #expect(c.seq == 1)
    }

    @Test func rejectedActionsChangeNothing() {
        let host = makeHost()
        let (a, _) = join(host, "a")
        var reason: String?
        a.onRejected = { reason = $0 }
        a.send(.add(-1))
        #expect(reason == "No negatives.")
        #expect(host.seq == 0 && a.state?.total == 0)
    }

    @Test func reconnectingPlayerCatchesUp() {
        let host = makeHost()
        let (a, aSide) = join(host, "a")
        let (b, _) = join(host, "b")
        a.send(.add(1))
        aSide.cancel()                      // a's phone locks
        b.send(.add(7))
        host.emit([.added(100, by: "host")])
        #expect(a.seq == 1)                 // missed two events

        let (hostSide, playerSide) = MemoryChannel.pair()
        hostSide.start()
        host.attach(hostSide)
        a.connect(playerSide)               // phone wakes up
        #expect(a.state == host.state)
        #expect(a.seq == 3)
        #expect(host.players.count == 2)
    }

    @Test func gapTriggersResync() throws {
        let host = makeHost()
        let (a, _) = join(host, "a")
        let (spyHost, spyPlayer) = MemoryChannel.pair()
        // Feed `a` a skipped event by hand through a second channel.
        var asked = false
        spyHost.onMessage = { data in
            if case .resync = try? JSONDecoder().decode(Wire.ToHost<Counter>.self, from: data) { asked = true }
        }
        spyHost.start()
        a.connect(spyPlayer)
        let snap = try JSONEncoder().encode(Wire.ToPlayer<Counter>.snapshot(seq: 0, state: .init()))
        spyHost.send(snap)
        let skip = try JSONEncoder().encode(Wire.ToPlayer<Counter>.event(seq: 2, .added(1, by: "x")))
        spyHost.send(skip)
        #expect(asked)
        #expect(a.seq == 0)
    }

    @Test func versionMismatchIsRefused() throws {
        let host = makeHost()
        let (hostSide, playerSide) = MemoryChannel.pair()
        hostSide.start()
        host.attach(hostSide)
        var refused: String?
        playerSide.onMessage = { data in
            if case let .refused(r) = try? JSONDecoder().decode(Wire.ToPlayer<Counter>.self, from: data) { refused = r }
        }
        playerSide.start()
        playerSide.send(try JSONEncoder().encode(Wire.ToHost<Counter>.hello(version: 99, player: PlayerID("old"), lastSeq: nil)))
        #expect(refused != nil)
        #expect(host.players.isEmpty)
    }
}
