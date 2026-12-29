import Foundation

/// The WebSocket to `<relay>/r/<room>?role=…`. Pings keep it alive through NAT
/// and notice dead ones; drops reconnect with backoff until `stop()`.
@MainActor
final class RelaySocket {
    enum Event {
        /// The relay answered a ping, so the socket is up.
        case connected
        case note([String: String])
        case data(Data)
        /// The socket dropped; it reconnects on its own.
        case down(String)
        /// Closed for good (replaced by a newer host, or the room is full).
        case closed(String)
    }

    var onEvent: (@MainActor (Event) -> Void)?

    private let url: URL
    private let session: URLSession
    private var task: URLSessionWebSocketTask?
    /// Bumped on every reconnect so callbacks from an old socket are ignored.
    private var generation = 0
    private var stopped = true
    private var connected = false
    private var backoff: TimeInterval = 1
    private var retry: Task<Void, Never>?
    private var nextPing: Task<Void, Never>?
    private var pongDue: Task<Void, Never>?

    /// Close codes the relay uses when it won't take this socket back.
    private nonisolated static let finalCodes: [Int: String] = [
        4000: "Another host took over this room.",
        4001: "The room is full.",
    ]

    init(relay: URL, room: String, role: RelayRole, session: URLSession = .shared) {
        var c = URLComponents(url: relay.appendingPathComponent("r").appendingPathComponent(room),
                              resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "role", value: role.rawValue)]
        url = c.url!
        self.session = session
    }

    func start() {
        guard stopped else { return }
        stopped = false
        connect()
    }

    func stop() {
        stopped = true
        retry?.cancel()
        teardown()
    }

    func send(_ data: Data) {
        task?.send(.data(data)) { _ in }
    }

    private func connect() {
        teardown()
        let gen = generation
        let t = session.webSocketTask(with: url)
        t.maximumMessageSize = 2 << 20
        task = t
        t.resume()
        receive(t, gen)
        ping(t, gen)
    }

    private func teardown() {
        generation += 1
        connected = false
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        nextPing?.cancel()
        pongDue?.cancel()
    }

    private func drop(_ why: String) {
        teardown()
        onEvent?(.down(why))
        let delay = backoff * Double.random(in: 0.8...1.2)
        backoff = min(backoff * 2, 30)
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, !self.stopped else { return }
            self.connect()
        }
    }

    private enum Incoming: Sendable { case data(Data), text(String), failed(String), closed(String) }

    private func receive(_ t: URLSessionWebSocketTask, _ gen: Int) {
        t.receive { [weak self] result in
            let msg: Incoming = switch result {
            case .success(.data(let d)): .data(d)
            case .success(.string(let s)): .text(s)
            case .success: .text("")
            case .failure(let e):
                if let why = RelaySocket.finalCodes[t.closeCode.rawValue] { .closed(why) } else { .failed(e.localizedDescription) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    switch msg {
                    case .failed(let why): return self.drop(why)
                    case .closed(let why):
                        self.stop()
                        self.onEvent?(.closed(why))
                        return
                    case .text(let s):
                        if let note = try? JSONDecoder().decode([String: String].self, from: Data(s.utf8)) {
                            self.onEvent?(.note(note))
                        }
                    case .data(let d): self.onEvent?(.data(d))
                    }
                    if gen == self.generation { self.receive(t, gen) }
                }
            }
        }
    }

    private func ping(_ t: URLSessionWebSocketTask, _ gen: Int) {
        t.sendPing { [weak self] error in
            let failed = error?.localizedDescription
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    if let failed { return self.drop(failed) }
                    self.backoff = 1
                    self.pongDue?.cancel()
                    if !self.connected {
                        self.connected = true
                        self.onEvent?(.connected)
                    }
                    self.nextPing = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(20))
                        guard let self, !Task.isCancelled, gen == self.generation else { return }
                        self.ping(t, gen)
                    }
                }
            }
        }
        pongDue?.cancel()
        pongDue = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            self.drop("The relay stopped answering.")
        }
    }
}
