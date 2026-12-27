import CampfireCore
import Foundation
import Network

/// Runs on a phone. Lists the rooms of one game being hosted on the local network.
@MainActor
public final class LANBrowser {
    public let service: LANService
    /// Room names, sorted.
    public private(set) var rooms: [String] = []
    public var onChange: (@MainActor ([String]) -> Void)?
    /// Set when browsing can't work, most often because local network access was denied.
    public var onProblem: (@MainActor (String) -> Void)?

    private var browser: NWBrowser?

    public init(service: LANService) {
        self.service = service
    }

    public func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: service.type, domain: "local."), using: NWParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.update(results) }
        }
        b.stateUpdateHandler = { [weak self] s in
            MainActor.assumeIsolated {
                switch s {
                case .failed(let e), .waiting(let e): self?.onProblem?(e.localizedDescription)
                default: break
                }
            }
        }
        browser = b
        b.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        let game = service.game
        let names = results.compactMap { r -> String? in
            guard case let .service(name, _, _, _) = r.endpoint,
                  case let .bonjour(txt) = r.metadata, txt["game"] == game else { return nil }
            return name
        }
        let sorted = Array(Set(names)).sorted()
        guard sorted != rooms else { return }
        rooms = sorted
        onChange?(sorted)
    }
}
