# Campfire

Swift networking for party games where one Mac hosts and everyone plays on
their iPhone. The host holds the one true game state; phones send actions and
stay in sync, even when they drop off and come back.

**Status: early.** The sync layer works and is tested. The transports are next.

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
| `CampfireLAN` | Phones on the same Wi-Fi (Bonjour) | planned |
| `CampfireRelay` | Phones anywhere, through a relay (`relay/`) | planned |
| `CampfirePeer` | Phones nearby with no router (MultipeerConnectivity, up to 8) | planned |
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

On the Mac:

```swift
let host = GameHost<Counter>(state: .init()) { player, action, state in
    switch action {
    case let .add(n) where n < 0: .failure(.init("No negatives."))
    case let .add(n): .success([.added(n)])
    }
}
host.attach(channel)          // once per incoming connection
host.emit([.added(10)])       // events the host causes on its own
```

On each phone:

```swift
let me = GamePlayer<Counter>(id: PlayerID(deviceID))
me.onChange = { state in render(state) }
me.connect(channel)
me.send(.add(2))
```

## Develop

```sh
swift test
```

Requires Swift 6.2, macOS 14 or iOS 17.

## License

MIT
