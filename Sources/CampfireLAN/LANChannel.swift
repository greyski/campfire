import CampfireCore
import Foundation
import Network

/// One TCP connection carrying length-prefixed messages.
@MainActor
public final class LANChannel: Channel {
    public var onMessage: (@MainActor (Data) -> Void)?
    public var onState: (@MainActor (ChannelState) -> Void)?
    public var isReady: Bool { connection.state == .ready }

    let connection: NWConnection
    private var buffer = Data()
    private var unviable: Task<Void, Never>?
    private var started = false
    static let maxMessage = 32 << 20
    /// How long a ready connection may have no usable network path before it's given up.
    static let viabilityGrace: Duration = .seconds(4)

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    /// A connection to a room found by `LANBrowser` (or known by name).
    public static func dial(_ room: Room, service: LANService) -> LANChannel {
        let endpoint = NWEndpoint.service(name: room.name, type: service.type, domain: "local.", interface: nil)
        return LANChannel(NWConnection(to: endpoint, using: LANService.parameters(for: room)))
    }

    /// A connection to a known address, for tests and manual setups.
    public static func dial(_ room: Room, host: String, port: UInt16) -> LANChannel {
        let endpoint = NWEndpoint.hostPort(host: .init(host), port: .init(rawValue: port)!)
        return LANChannel(NWConnection(to: endpoint, using: LANService.parameters(for: room)))
    }

    public func start() {
        guard !started else { return }
        started = true
        connection.stateUpdateHandler = { [weak self] s in
            MainActor.assumeIsolated { self?.changed(s) }
        }
        // A dead network path otherwise goes unnoticed until keepalives time out.
        connection.viabilityUpdateHandler = { [weak self] viable in
            MainActor.assumeIsolated { self?.viability(viable) }
        }
        receive()
        connection.start(queue: .main)
    }

    public func cancel() {
        unviable?.cancel()
        connection.cancel()
    }

    public func send(_ message: Data) {
        guard isReady else { return }
        var len = UInt32(message.count).bigEndian
        connection.send(content: Data(bytes: &len, count: 4) + message, completion: .contentProcessed { _ in })
    }

    private func changed(_ s: NWConnection.State) {
        let state: ChannelState = switch s {
        case .setup, .preparing: .connecting
        case .ready: .ready
        case .waiting(.tls), .failed(.tls): .refused("Wrong room code.")
        case .waiting(let e): .waiting(e.localizedDescription)
        case .failed(let e): .failed(e.localizedDescription)
        case .cancelled: .cancelled
        @unknown default: .connecting
        }
        onState?(state)
    }

    private func viability(_ viable: Bool) {
        unviable?.cancel()
        unviable = nil
        guard !viable else { return }
        unviable = Task { [weak self] in
            try? await Task.sleep(for: LANChannel.viabilityGrace)
            guard let self, !Task.isCancelled, self.isReady else { return }
            self.cancel()
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data { self.buffer.append(data) }
                while self.buffer.count >= 4 {
                    let len = self.buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
                    guard len <= LANChannel.maxMessage else { self.cancel(); return }
                    guard self.buffer.count >= 4 + len else { break }
                    let start = self.buffer.startIndex
                    let body = self.buffer.subdata(in: start + 4 ..< start + 4 + len)
                    self.buffer.removeSubrange(start ..< start + 4 + len)
                    self.onMessage?(body)
                }
                if done || error != nil { self.cancel() } else { self.receive() }
            }
        }
    }
}
