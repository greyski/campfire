# Campfire relay

Lets players reach a host when they aren't on the same network. A Cloudflare
Worker with one Durable Object per room.

- `GET /r/<room>?role=host|player` opens a WebSocket. A room holds one host and
  up to 16 players; a new host replaces the old one.
- The relay gives each player socket a 4-byte id. Player messages reach the host
  prefixed with that id; the host prefixes each message with the id it's for.
- Its own text notes: `{"join":"<id>"}` and `{"leave":"<id>"}` to the host,
  `{"host":"up"}` and `{"host":"down"}` to players.
- Messages are sealed end to end with keys derived from the room code, with
  replay protection per player. The room id is a hash of a separately derived
  secret, so the relay can't read or forge anything. It stores nothing and
  doesn't log payloads.
- It uses the WebSocket Hibernation API, so idle rooms cost nothing.

## Limits

| Limit | Value | When exceeded |
| --- | --- | --- |
| Room id / role | 64 lowercase hex / `host` or `player` | HTTP 400 |
| Players per room | 16 | oldest closed with 4001 |
| Connection attempts per IP | 120 per minute (approximate, per location) | HTTP 429 |
| Message size | 1 MB (the apps split bigger messages) | close 1009 |
| Text from clients | not allowed | close 1003 |
| Messages per socket | host 400/s, player 50/s, with bursts | close 4008 |
| Bytes per socket | host 80 MB/min, player 10 MB/min, with bursts | close 4009 |
| Idle socket | no client messages for 24 h | close 4002 |

Close code 4000 means a newer host took the room.

## Run it locally

```sh
npm install
npx wrangler dev --local     # ws://127.0.0.1:8787
npm run smoke                # in another terminal
CAMPFIRE_RELAY=ws://127.0.0.1:8787 swift test   # from the repo root: whole games through it
```

Locally, a close frame the relay sends can lag until the room hibernates (about
10 seconds); the smoke test allows for it.

## Host your own

1. `npm install`, then `npx wrangler login`.
2. Optionally add a `routes` entry in `wrangler.toml` for your own domain;
   otherwise it's served on `campfire-relay.<account>.workers.dev`. Give the
   `[[ratelimits]]` binding a `namespace_id` not used elsewhere in your account.
3. `npx wrangler deploy`.

The free Workers plan is enough.
