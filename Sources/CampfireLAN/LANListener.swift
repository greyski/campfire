import CampfireCore
import Foundation
import Network

/// Runs on the host. Advertises the room on the local network and hands every
/// incoming connection to `onChannel`, usually `GameHost.attach`. Stopping it
/// closes those connections too.
@MainActor
public final class LANListener {
    public enum State: Equatable, Sendable {
        case starting
        /// Listening; `port` is the TCP port in use.
        case ready(port: UInt16)
        case failed(String)
        case stopped
    }

    public let room: Room
    public let service: LANService
    public private(set) var state: State = .stopped
    public var onChannel: (@MainActor (any Channel) -> Void)?
    public var onState: (@MainActor (State) -> Void)?

    private let advertise: Bool
    private let port: UInt16?
    private var listener: NWListener?
    private var accepted: [NWConnection] = []

    /// - Parameters:
    ///   - advertise: Announce the room over Bonjour. Off for tests that dial the port directly.
    ///   - port: A fixed TCP port, or nil to let the system pick one.
    public init(room: Room, service: LANService, advertise: Bool = true, port: UInt16? = nil) {
        self.room = room
        self.service = service
        self.advertise = advertise
        self.port = port
    }

    public func start() {
        guard listener == nil else { return }
        let params = LANService.parameters(for: room)
        do {
            let l = if let port, let p = NWEndpoint.Port(rawValue: port) {
                try NWListener(using: params, on: p)
            } else {
                try NWListener(using: params)
            }
            if advertise {
                l.service = NWListener.Service(name: room.name, type: service.type, txtRecord: service.txt)
            }
            l.stateUpdateHandler = { [weak self, weak l] s in
                MainActor.assumeIsolated {
                    guard let self, let l, l === self.listener else { return }
                    switch s {
                    case .ready: self.set(.ready(port: l.port?.rawValue ?? 0))
                    case .failed(let e):
                        self.listener = nil
                        l.cancel()
                        self.set(.failed(e.localizedDescription))
                    case .waiting(let e): self.set(.failed(e.localizedDescription))
                    case .cancelled: self.set(.stopped)
                    default: break
                    }
                }
            }
            l.newConnectionHandler = { [weak self] c in
                MainActor.assumeIsolated {
                    guard let self else { c.cancel(); return }
                    self.accepted.removeAll { if case .cancelled = $0.state { true } else { false } }
                    self.accepted.append(c)
                    let ch = LANChannel(c)
                    ch.start()
                    self.onChannel?(ch)
                }
            }
            listener = l
            set(.starting)
            l.start(queue: .main)
        } catch {
            set(.failed(error.localizedDescription))
        }
    }

    public func stop() {
        let l = listener
        listener = nil
        l?.cancel()
        accepted.forEach { $0.cancel() }
        accepted = []
        set(.stopped)
    }

    private func set(_ s: State) {
        guard s != state else { return }
        state = s
        onState?(s)
    }
}
