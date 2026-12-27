import Campfire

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

    @MainActor
    static func host() -> GameHost<Counter> {
        GameHost(state: .init()) { player, action, _ in
            switch action {
            case let .add(n) where n < 0: .failure(.init("No negatives."))
            case let .add(n): .success([.added(n, by: player.raw)])
            }
        }
    }
}

/// Waits for a condition that network callbacks will make true.
@MainActor
func eventually(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
