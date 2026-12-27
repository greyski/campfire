# Campfire relay

Not built yet. A Cloudflare Worker with one Durable Object per game room, so
players on other networks (or cellular) can reach the host.

- The host and every player open an outgoing WebSocket to the room, so no
  ports need opening on anyone's router.
- A room holds one host and many players. Player messages go to the host;
  host messages go to one player or all of them.
- Messages are sealed end to end with keys from the room's join secret, so the
  relay can't read or forge anything, and it stores nothing.
