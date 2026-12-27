import Foundation

/// One player's copy of the game. Applies the host's events in order, asks for
/// a fresh snapshot when it notices a gap, and redials when the connection drops.
@MainActor
public final class GamePlayer<G: Game> {
    public enum Link: Equatable, Sendable {
        case offline
        case connecting
        /// Connected and holding the host's current state.
        case online
        /// The host won't take this player; redialing won't help.
        case refused(String)
    }

    public let id: PlayerID
    /// Nil until the first snapshot arrives.
    public private(set) var state: G.State?
    public private(set) var seq: Int?
    public private(set) var link: Link = .offline
    public var onChange: (@MainActor (G.State) -> Void)?
    public var onEvent: (@MainActor (G.Event) -> Void)?
    public var onRejected: (@MainActor (String) -> Void)?
    public var onLink: (@MainActor (Link) -> Void)?

    /// How long one attempt may take before it's dropped and tried again.
    public var attemptTimeout: Duration = .seconds(10)

    private var channel: (any Channel)?
    private var dial: (@MainActor () -> any Channel)?
    private var pending: Task<Void, Never>?
    private var failures = 0

    public init(id: PlayerID) { self.id = id }

    /// Connects with `dial`, and dials again whenever the connection drops,
    /// backing off up to 10 seconds between tries.
    public func connect(redialing dial: @escaping @MainActor () -> any Channel) {
        self.dial = dial
        failures = 0
        use(dial())
    }

    /// Connects over one channel, without redialing.
    public func connect(_ channel: any Channel) {
        dial = nil
        use(channel)
    }

    public func disconnect() {
        dial = nil
        drop()
        set(.offline)
    }

    public func send(_ action: G.Action) { send(.action(action)) }

    private func use(_ c: any Channel) {
        drop()
        channel = c
        set(.connecting)
        c.onMessage = { [weak self] in self?.receive($0) }
        c.onState = { [weak self, weak c] s in
            guard let self, let c, c === self.channel else { return }
            switch s {
            case .connecting: break
            case .ready: self.hello()
            case .refused(let why): self.refuse(why)
            case .waiting, .failed, .cancelled: self.lost()
            }
        }
        pending = Task { [weak self, weak c] in
            guard let self else { return }
            try? await Task.sleep(for: self.attemptTimeout)
            guard !Task.isCancelled, let c, c === self.channel, self.link == .connecting else { return }
            self.lost()
        }
        if c.isReady { hello() } else { c.start() }
    }

    /// Forgets the current channel without reacting to its own close.
    private func drop() {
        pending?.cancel()
        let c = channel
        channel = nil
        c?.cancel()
    }

    private func lost() {
        drop()
        guard let dial else { return set(.offline) }
        set(.connecting)
        let delay = Duration.seconds(min(1 << min(failures, 4), 10))
        failures += 1
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.dial != nil else { return }
            self.use(dial())
        }
    }

    private func refuse(_ why: String) {
        dial = nil
        drop()
        set(.refused(why))
    }

    private func hello() {
        send(.hello(version: Wire.version, player: id, lastSeq: seq))
    }

    private func receive(_ data: Data) {
        guard let msg = try? JSONDecoder().decode(Wire.ToPlayer<G>.self, from: data) else { return }
        switch msg {
        case let .snapshot(s, st):
            seq = s
            state = st
            failures = 0
            set(.online)
            onChange?(st)
        case let .event(s, e):
            guard var st = state, let have = seq, s > have else { return }
            guard s == have + 1 else { return send(.resync) }
            G.apply(e, to: &st)
            state = st
            seq = s
            onEvent?(e)
            onChange?(st)
        case let .rejected(why): onRejected?(why)
        case let .refused(why): refuse(why)
        }
    }

    private func send(_ msg: Wire.ToHost<G>) {
        channel?.send(json: msg)
    }

    private func set(_ l: Link) {
        guard l != link else { return }
        link = l
        onLink?(l)
    }
}
