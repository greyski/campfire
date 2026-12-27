import CampfireCore
import CryptoKit
import Foundation
import Network

/// The Bonjour service a game advertises. Every game can share the default
/// type; `game` goes in the TXT record so browsers only list their own game.
///
/// iOS apps must list `type` under `NSBonjourServices` and explain local
/// network use in `NSLocalNetworkUsageDescription`, or iOS blocks them.
public struct LANService: Sendable, Hashable {
    public static let defaultType = "_campfire._tcp"
    public var game: String
    public var type: String

    public init(game: String, type: String = LANService.defaultType) {
        self.game = game
        self.type = type
    }

    var txt: NWTXTRecord {
        var r = NWTXTRecord()
        r["game"] = game
        return r
    }

    /// TLS over TCP, authenticated by the room key alone. Only devices that know
    /// the room code can connect, and everything sent is encrypted.
    static func parameters(for room: Room) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        let identity = Data("campfire".utf8)
        room.key.withUnsafeBytes { k in
            identity.withUnsafeBytes { i in
                sec_protocol_options_add_pre_shared_key(sec, DispatchData(bytes: k) as __DispatchData,
                                                        DispatchData(bytes: i) as __DispatchData)
            }
        }
        sec_protocol_options_append_tls_ciphersuite(sec, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let tcp = NWProtocolTCP.Options()
        // Notice a phone that vanished (walked away, battery died) within about 25 seconds.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.noDelay = true
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = false
        return p
    }
}
