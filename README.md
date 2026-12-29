# Campfire

Swift networking for party games where one Mac hosts and everyone plays on
their iPhone. The host holds the one true game state; phones send actions and
stay in sync, even when they drop off and come back.

**Status: early.** Game sync, local Wi-Fi and the relay work and are tested.
The no-router transport is next.

## How it works

- **The host decides.** Players send `Action`s. The host's rules turn each one
  into `Event`s, or reject it. Events are numbered and sent to every player.
- **Everyone applies the same events.** `apply` is deterministic, so every copy
  of the state stays identical.
- **Gaps heal themselves.** A player that misses an event (phone locked, Wi-Fi
  blip) asks for a snapshot and carries on. Reconnecting does the same.
- **Transport doesn't matter.** Anything that moves whole messages both ways is
  a `Channel`.

## Transports

| Module | Reaches | Status |
| --- | --- | --- |
| `CampfireLAN` | Phones on the same Wi-Fi (Bonjour, TLS) | done |
| `CampfireRelay` | Phones anywhere, through a relay (`relay/`) | done |
| Peer-to-peer | Phones nearby with no router (MultipeerConnectivity, up to 8) | planned |
| `MemoryChannel` | Same process: tests, or a host who also plays | done |

## Use it

Add the package in Xcode (File > Add Package Dependencies) with this repo's URL,
or in `Package.swift`:

```swift
.package(url: "https://github.com/greyski/campfire", branch: "main")
```

Describe your game:

```swift
import Campfire

enum Counter: Game {
    struct State: Codable, Sendable { var total = 0 }
    enum Action: Codable, Sendable { case add(Int) }
    enum Event: Codable, Sendable { case added(Int) }

    static func apply(_ event: Event, to state: inout State) {
        switch event { case let .added(n): state.total += n }
    }
}
```

On the Mac, open a room and host it on the local network:

```swift
import Campfire
import CampfireLAN

let room = Room.fresh(name: "Grey's Mac")   // show room.code, or a QR of room.link(scheme:)
let service = LANService(game: "counter")

let host = GameHost<Counter>(state: .init()) { player, action, state in
    switch action {
    case let .add(n) where n < 0: .failure(.init("No negatives."))
    case let .add(n): .success([.added(n)])
    }
}
let listener = LANListener(room: room, service: service)
listener.onChannel = { host.attach($0) }
listener.start()

host.emit([.added(10)])       // events the host causes on its own
```

On each phone, find the room, type its code, and play:

```swift
let browser = LANBrowser(service: service)
browser.onChange = { names in showRooms(names) }
browser.start()

let room = Room(name: pickedName, code: typedCode)
let me = GamePlayer<Counter>(id: PlayerID(deviceID))
me.onChange = { state in render(state) }
me.onLink = { link in showStatus(link) }    // .connecting, .online, .refused("Wrong room code.")
me.connect(redialing: { LANChannel.dial(room, service: service) })
me.send(.add(2))
```

The player redials on its own when the phone wakes up or Wi-Fi blips, and
catches up from a snapshot.

### Players on other networks

Open the room on a relay too. `wss://campfire.kingween.com` is the shared
default; `relay/` is the Cloudflare Worker if you'd rather run your own. Players
far away join with just the code:

```swift
import CampfireRelay

let relayHost = RelayHost(room: room)          // or relay: yourRelayURL
relayHost.onChannel = { host.attach($0) }
relayHost.start()

// On a phone: nearby, try Wi-Fi first and fall back to the relay...
me.connect(redialing: {
    FallbackChannel([{ LANChannel.dial(room, service: service) }, { RelayChannel.dial(room) }])
})
// ...or from anywhere, with only the code.
me.connect(redialing: { RelayChannel.dial(Room(name: "", code: typedCode)) })
```

### iOS setup

Local networking needs two keys in the app's Info.plist, or iOS blocks it:

```xml
<key>NSBonjourServices</key>
<array><string>_campfire._tcp</string></array>
<key>NSLocalNetworkUsageDescription</key>
<string>Finds and joins games hosted on this Wi-Fi.</string>
```

### Room codes

A room's 6-character code is its only secret: every connection is encrypted
with a key derived from it, and a wrong code is refused. Codes are short so
people can type them, which suits a living room but not anything sensitive.

## Demo: 21

`Examples/TwentyOne` is a game of 21 against the house. The Mac host app is the
dealer and holds the deck; each iPhone (or simulator) is a player.

```sh
Examples/TwentyOne/run.sh 3   # host on this Mac + 3 simulators, all seated
```

Everyone plays against the dealer, all at once. The dealer follows standard
rules: one card up and a hole card that never leaves the Mac until it's flipped,
a peek for blackjack behind an ace or ten, then draw to 17 and stand on all 17s.
The host auto-deals; the first simulator is yours and the rest play basic
strategy on their own (`AUTO_ALL=1` makes them all auto-play). The room also
opens on the shared relay (`RELAY=ws://127.0.0.1:8787` for a local one,
`RELAY=off` for none), and `REMOTE=1` makes the simulators join through it by
code alone. Rule tests:
`xcodebuild test -scheme TwentyOneTests` in `Examples/TwentyOne`.

Needs [XcodeGen](https://github.com/yonaskolb/XcodeGen). The first run asks to
allow local network access for the host app.

## Develop

```sh
swift test
```

Requires Swift 6.2, macOS 14 or iOS 17. The network tests use loopback, so they
need no local network permission.

## License

MIT
