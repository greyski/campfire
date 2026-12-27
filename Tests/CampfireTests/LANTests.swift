import Campfire
import CampfireLAN
import Testing

/// Real TLS-over-TCP connections on loopback. Bonjour is skipped so no
/// local network permission is needed.
@MainActor
@Suite(.serialized) struct LANTests {
    let room = Room.fresh(name: "Test Room")
    let service = LANService(game: "counter")

    func listen(_ host: GameHost<Counter>, port: UInt16? = nil) async throws -> (LANListener, UInt16) {
        let listener = LANListener(room: room, service: service, advertise: false, port: port)
        listener.onChannel = { host.attach($0) }
        listener.start()
        var bound: UInt16?
        _ = await eventually {
            if case let .ready(p) = listener.state { bound = p }
            return bound != nil
        }
        return (listener, try #require(bound))
    }

    @Test func playersSyncOverTheNetwork() async throws {
        let host = Counter.host()
        let (listener, port) = try await listen(host)
        defer { listener.stop() }

        let a = GamePlayer<Counter>(id: PlayerID("a"))
        let b = GamePlayer<Counter>(id: PlayerID("b"))
        a.connect(redialing: { LANChannel.dial(room, host: "127.0.0.1", port: port) })
        b.connect(redialing: { LANChannel.dial(room, host: "127.0.0.1", port: port) })
        #expect(await eventually { a.link == .online && b.link == .online })

        a.send(.add(2))
        b.send(.add(3))
        #expect(await eventually { a.state?.total == 5 && b.state?.total == 5 })
        #expect(a.state == host.state && b.state == host.state)
        a.disconnect()
        b.disconnect()
    }

    @Test func wrongCodeIsRefused() async throws {
        let host = Counter.host()
        let (listener, port) = try await listen(host)
        defer { listener.stop() }

        let wrong = Room(name: room.name, code: room.code == "AAAAAA" ? "BBBBBB" : "AAAAAA")
        let p = GamePlayer<Counter>(id: PlayerID("x"))
        p.connect(redialing: { LANChannel.dial(wrong, host: "127.0.0.1", port: port) })
        #expect(await eventually { if case .refused = p.link { true } else { false } })
        #expect(host.players.isEmpty)
    }

    @Test func playerRedialsAfterTheHostComesBack() async throws {
        let host = Counter.host()
        var (listener, port) = try await listen(host)

        let a = GamePlayer<Counter>(id: PlayerID("a"))
        a.connect(redialing: { LANChannel.dial(room, host: "127.0.0.1", port: port) })
        #expect(await eventually { a.link == .online })
        a.send(.add(1))
        #expect(await eventually { a.seq == 1 })

        listener.stop()                       // host drops off the network
        #expect(await eventually { a.link == .connecting })
        host.emit([.added(9, by: "host")])    // a misses this

        (listener, _) = try await listen(host, port: port)
        defer { listener.stop() }
        #expect(await eventually(.seconds(15)) { a.link == .online && a.seq == 2 })
        #expect(a.state == host.state)
        a.disconnect()
    }
}
