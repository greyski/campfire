import Campfire
@testable import CampfireRelay
import CryptoKit
import Foundation
import Testing

@Suite struct RelayCryptoTests {
    let keys = RelayKeys(Room(name: "x", code: "K7PX3M"))

    @Test func roomIdComesFromTheCodeAlone() {
        #expect(RelayKeys(Room(name: "Other name", code: "k7px-3m")).room == keys.room)
        #expect(RelayKeys(Room(name: "x", code: "K7PX3N")).room != keys.room)
        #expect(keys.room.count == 64)
    }

    @Test func framesDontOpenInTheWrongDirection() throws {
        let sealed = try keys.seal(Data("hi".utf8), from: .host, context: Data())
        #expect(try keys.open(sealed, as: .player, context: Data()) == Data("hi".utf8))
        #expect(throws: (any Error).self) { try keys.open(sealed, as: .host, context: Data()) }
    }

    /// Runs a hello exchange and returns two linked sessions.
    func linked() throws -> (RelaySession, RelaySession) {
        var host = RelaySession(keys: keys, role: .host)
        var player = RelaySession(keys: keys, role: .player)
        let hello = try player.restart()
        guard case let .peer(_, answer?) = try host.open(hello) else { throw CryptoKitError.authenticationFailure }
        _ = try player.open(answer)
        return (host, player)
    }

    @Test func messagesFlowAfterHellos() throws {
        var (host, player) = try linked()
        #expect(try host.open(player.seal(Data("a".utf8))) == .message(Data("a".utf8)))
        #expect(try player.open(host.seal(Data("b".utf8))) == .message(Data("b".utf8)))
    }

    @Test func replayedFramesFail() throws {
        var (host, player) = try linked()
        let one = try player.seal(Data("1".utf8))
        let two = try player.seal(Data("2".utf8))
        _ = try host.open(two)
        #expect(throws: (any Error).self) { try host.open(two) }
        #expect(throws: (any Error).self) { try host.open(one) }
    }

    @Test func framesFromAnEarlierSessionFail() throws {
        var (host, player) = try linked()
        let old = try player.seal(Data("old".utf8))
        let hello = try host.restart()
        guard case let .peer(_, answer?) = try player.open(hello) else { throw CryptoKitError.authenticationFailure }
        _ = try host.open(answer)
        #expect(throws: (any Error).self) { try host.open(old) }
    }

    @Test func piecesRoundTrip() {
        let big = Data((0..<1_000_000).map { UInt8($0 % 251) })
        var r = Reassembler()
        var whole: Data?
        for p in Reassembler.pieces(of: big, chunk: 100_000) { whole = r.add(p) ?? whole }
        #expect(whole == big)
        #expect(r.pending == 0)
    }

    @Test func oversizedMessagesAreDropped() {
        var r = Reassembler(maxMessage: 10)
        let out = Reassembler.pieces(of: Data(count: 30), chunk: 8).compactMap { r.add($0) }
        #expect(out.isEmpty)
    }
}

@MainActor
@Suite struct FallbackTests {
    /// A channel that only comes up when told to.
    final class Pending: Channel {
        var onMessage: (@MainActor (Data) -> Void)?
        var onState: (@MainActor (ChannelState) -> Void)?
        var isReady = false
        var cancelled = false
        var sent: [Data] = []
        func start() {}
        func cancel() { cancelled = true }
        func send(_ message: Data) { sent.append(message) }
        func up() { isReady = true; onState?(.ready) }
    }

    @Test func firstChoiceWinsWhenItComesUp() {
        let lan = Pending(), relay = Pending()
        let f = FallbackChannel(stagger: .seconds(60), [{ lan }, { relay }])
        var states: [ChannelState] = []
        f.onState = { states.append($0) }
        f.start()
        lan.up()
        #expect(f.isReady)
        #expect(states.last == .ready)
        f.send(Data([1]))
        #expect(lan.sent == [Data([1])])
    }

    @Test func fallbackStartsAfterTheStaggerAndCanWin() async {
        let lan = Pending(), relay = Pending()
        var relayStarted = false
        let f = FallbackChannel(stagger: .milliseconds(50), [{ lan }, { relayStarted = true; return relay }])
        f.start()
        #expect(await eventually { relayStarted })
        relay.up()
        #expect(f.isReady)
        #expect(lan.cancelled)
    }

    @Test func aFailureStartsTheNextRightAway() {
        let lan = Pending(), relay = Pending()
        var relayStarted = false
        let f = FallbackChannel(stagger: .seconds(60), [{ lan }, { relayStarted = true; return relay }])
        f.start()
        lan.onState?(.failed("no route"))
        #expect(relayStarted)
    }

    @Test func refusedIsPassedOn() {
        let lan = Pending()
        let f = FallbackChannel(stagger: .seconds(60), [{ lan }])
        var last: ChannelState?
        f.onState = { last = $0 }
        f.start()
        lan.onState?(.refused("Wrong room code."))
        #expect(last == .refused("Wrong room code."))
    }
}

/// Whole games through a running relay. Start one with `npx wrangler dev --local`
/// in relay/ and set CAMPFIRE_RELAY=ws://127.0.0.1:8787.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CAMPFIRE_RELAY"] != nil))
struct RelayGameTests {
    let relay = URL(string: ProcessInfo.processInfo.environment["CAMPFIRE_RELAY"] ?? "ws://127.0.0.1:8787")!

    func open(_ room: Room) -> (GameHost<Counter>, RelayHost) {
        let host = Counter.host()
        let rh = RelayHost(room: room, relay: relay)
        rh.onChannel = { host.attach($0) }
        rh.start()
        return (host, rh)
    }

    @Test func playersSyncThroughTheRelay() async {
        let room = Room.fresh(name: "Relay")
        let (host, rh) = open(room)
        defer { rh.stop() }
        let a = GamePlayer<Counter>(id: PlayerID("a")), b = GamePlayer<Counter>(id: PlayerID("b"))
        a.connect(redialing: { RelayChannel.dial(room, relay: relay) })
        b.connect(redialing: { RelayChannel.dial(room, relay: relay) })
        #expect(await eventually(.seconds(10)) { a.link == .online && b.link == .online })
        a.send(.add(2))
        b.send(.add(5))
        #expect(await eventually { a.state?.total == 7 && b.state?.total == 7 })
        #expect(a.state == host.state && b.state == host.state)
        a.disconnect()
        #expect(await eventually(.seconds(5)) { host.players == [PlayerID("b")] })
        b.disconnect()
    }

    @Test func playersCatchUpWhenTheHostComesBack() async {
        let room = Room.fresh(name: "Relay")
        let (host, rh) = open(room)
        let a = GamePlayer<Counter>(id: PlayerID("a"))
        a.connect(redialing: { RelayChannel.dial(room, relay: relay) })
        #expect(await eventually(.seconds(10)) { a.link == .online })
        a.send(.add(1))
        #expect(await eventually { a.seq == 1 })

        rh.stop()                                  // the Mac drops off
        #expect(await eventually(.seconds(5)) { a.link == .connecting })
        host.emit([.added(9, by: "host")])

        let again = RelayHost(room: room, relay: relay)
        again.onChannel = { host.attach($0) }
        again.start()
        defer { again.stop() }
        #expect(await eventually(.seconds(20)) { a.link == .online && a.seq == 2 })
        #expect(a.state == host.state)
        a.disconnect()
    }

    @Test func wrongCodeNeverReachesTheHost() async {
        let room = Room.fresh(name: "Relay")
        let (host, rh) = open(room)
        defer { rh.stop() }
        let wrong = Room(name: "", code: room.code == "AAAAAA" ? "BBBBBB" : "AAAAAA")
        let x = GamePlayer<Counter>(id: PlayerID("x"))
        x.connect(redialing: { RelayChannel.dial(wrong, relay: relay) })
        try? await Task.sleep(for: .seconds(2))
        #expect(x.link == .connecting)
        #expect(host.players.isEmpty)
        x.disconnect()
    }
}
