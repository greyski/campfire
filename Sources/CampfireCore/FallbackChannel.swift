import Foundation

/// Tries several ways to reach the same host, preferring the first: it starts
/// alone, the next joins if it hasn't come up after `stagger` (or right away if
/// it fails), and so on. The first to become ready wins and the rest are closed.
///
/// Typical use is local Wi-Fi first, then a relay.
@MainActor
public final class FallbackChannel: Channel {
    public var onMessage: (@MainActor (Data) -> Void)?
    public var onState: (@MainActor (ChannelState) -> Void)?
    public var isReady: Bool { winner?.isReady ?? false }

    private let dials: [@MainActor () -> any Channel]
    private let stagger: Duration
    private var tries: [any Channel] = []
    private var dead: Set<ObjectIdentifier> = []
    private var winner: (any Channel)?
    private var next: Task<Void, Never>?
    private var started = false

    public init(stagger: Duration = .seconds(3), _ dials: [@MainActor () -> any Channel]) {
        self.dials = dials
        self.stagger = stagger
    }

    public func start() {
        guard !started else { return }
        started = true
        onState?(.connecting)
        launchNext()
    }

    public func cancel() {
        next?.cancel()
        let all = tries
        tries = []
        winner = nil
        for c in all {
            c.onState = nil
            c.onMessage = nil
            c.cancel()
        }
        onState?(.cancelled)
    }

    public func send(_ message: Data) {
        winner?.send(message)
    }

    private func launchNext() {
        next?.cancel()
        guard winner == nil, tries.count < dials.count else { return }
        let c = dials[tries.count]()
        tries.append(c)
        c.onMessage = { [weak self, weak c] m in
            guard let self, let c, c === self.winner else { return }
            self.onMessage?(m)
        }
        c.onState = { [weak self, weak c] s in
            guard let self, let c else { return }
            self.changed(c, s)
        }
        next = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.stagger)
            guard !Task.isCancelled else { return }
            self.launchNext()
        }
        c.start()
        if c.isReady { win(c) }
    }

    private func changed(_ c: any Channel, _ s: ChannelState) {
        if let winner {
            if c === winner { onState?(s) }
            return
        }
        switch s {
        case .connecting: break
        case .ready: win(c)
        case .refused: onState?(s)
        case .waiting:
            launchNext()
        case .failed, .cancelled:
            dead.insert(ObjectIdentifier(c))
            if tries.count < dials.count {
                launchNext()
            } else if tries.allSatisfy({ dead.contains(ObjectIdentifier($0)) }) {
                onState?(s)
            }
        }
    }

    private func win(_ c: any Channel) {
        guard winner == nil else { return }
        next?.cancel()
        winner = c
        for other in tries where other !== c {
            other.onState = nil
            other.onMessage = nil
            other.cancel()
        }
        tries = [c]
        onState?(.ready)
    }
}
