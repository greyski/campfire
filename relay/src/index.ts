// A blind relay between one game host and its players.
//
// GET /r/<room>?role=host|player upgrades to a WebSocket. Each room is a
// Durable Object. The relay gives every player socket a short id and routes:
//
//   player -> relay: <payload>            relay -> host:   <id, 4 bytes><payload>
//   host   -> relay: <id, 4 bytes><payload>  relay -> player: <payload>
//
// Clients seal everything end to end, so the relay only sees ciphertext. It
// stores nothing and never logs payloads. Its own text notes:
//   to the host:    {"join":"<id>"}, {"leave":"<id>"}
//   to players:     {"host":"up"}, {"host":"down"}

import { DurableObject } from "cloudflare:workers";

interface Env {
  ROOMS: DurableObjectNamespace<Room>;
  // Optional so a deployment without the binding still runs, just unthrottled.
  CONNECTS?: RateLimit;
}

type Role = "host" | "player";

const ROOM = /^[0-9a-f]{64}$/;
const MAX_MESSAGE = 1 << 20;
const MAX_PLAYERS = 16;
const ID_BYTES = 4;

// Per-socket budgets: a burst allowance that refills at a steady rate. The host
// talks to every player, so it gets more.
const BUDGETS = {
  host: { messages: { burst: 2000, perSecond: 400 }, bytes: { burst: 64 << 20, perSecond: (80 << 20) / 60 } },
  player: { messages: { burst: 500, perSecond: 50 }, bytes: { burst: 16 << 20, perSecond: (10 << 20) / 60 } },
};

// Sockets with no client messages for this long are closed.
const IDLE_MS = 24 * 60 * 60 * 1000;
// How often a socket's last-activity time is saved so it survives hibernation.
const TOUCH_MS = 60 * 1000;

const HOST_UP = JSON.stringify({ host: "up" });
const HOST_DOWN = JSON.stringify({ host: "down" });

const isRole = (r: string | null): r is Role => r === "host" || r === "player";

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);
    const match = url.pathname.match(/^\/r\/([^/]*)$/);
    if (!match) return new Response("Not found", { status: 404 });

    const ip = req.headers.get("CF-Connecting-IP") ?? "unknown";
    if (env.CONNECTS && !(await env.CONNECTS.limit({ key: ip })).success) {
      return new Response("Too many connections", { status: 429, headers: { "Retry-After": "60" } });
    }

    const room = match[1];
    if (!ROOM.test(room) || !isRole(url.searchParams.get("role"))) {
      return new Response("Bad room or role", { status: 400 });
    }
    if (req.method !== "GET" || req.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("Expected a WebSocket", { status: 426 });
    }
    return env.ROOMS.get(env.ROOMS.idFromName(room)).fetch(req);
  },
} satisfies ExportedHandler<Env>;

interface Attachment {
  role: Role;
  /// Hex player id; empty for the host.
  id: string;
  joined: number;
  seen: number;
}

class Bucket {
  private level: number;
  private at = Date.now();

  constructor(private readonly limit: { burst: number; perSecond: number }) {
    this.level = limit.burst;
  }

  take(amount: number): boolean {
    const now = Date.now();
    this.level = Math.min(this.limit.burst, this.level + ((now - this.at) / 1000) * this.limit.perSecond);
    this.at = now;
    if (this.level < amount) return false;
    this.level -= amount;
    return true;
  }
}

export class Room extends DurableObject<Env> {
  // In memory only; after hibernation a socket starts with a full budget, which is fine since it was idle.
  private budgets = new WeakMap<WebSocket, { messages: Bucket; bytes: Bucket }>();

  async fetch(req: Request): Promise<Response> {
    const role = new URL(req.url).searchParams.get("role");
    if (!isRole(role)) return new Response("Bad role", { status: 400 });

    if (role === "host") {
      // A new host replaces the old one, say after the app restarts.
      for (const ws of this.ctx.getWebSockets("host")) ws.close(4000, "Replaced");
    } else {
      // Make room by dropping the oldest players; a dead socket can linger a while.
      const players = this.ctx.getWebSockets("player").sort((a, b) => attachment(a).joined - attachment(b).joined);
      for (const ws of players.slice(0, Math.max(0, players.length - MAX_PLAYERS + 1))) ws.close(4001, "Room full");
    }

    const { 0: client, 1: server } = new WebSocketPair();
    const id = role === "player" ? this.freshId() : "";
    this.ctx.acceptWebSocket(server, role === "player" ? ["player", id] : ["host"]);
    const now = Date.now();
    server.serializeAttachment({ role, id, joined: now, seen: now } satisfies Attachment);

    if ((await this.ctx.storage.getAlarm()) === null) await this.ctx.storage.setAlarm(now + IDLE_MS);

    const host = this.host();
    if (role === "host") {
      for (const p of this.ctx.getWebSockets("player")) {
        safeSend(server, JSON.stringify({ join: attachment(p).id }));
        safeSend(p, HOST_UP);
      }
    } else if (host) {
      safeSend(host, JSON.stringify({ join: id }));
      safeSend(server, HOST_UP);
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, message: ArrayBuffer | string): Promise<void> {
    if (typeof message === "string") {
      ws.close(1003, "Binary only");
      return;
    }
    if (message.byteLength > MAX_MESSAGE + ID_BYTES) {
      ws.close(1009, "Message too big");
      return;
    }
    const me = attachment(ws);
    const budget = this.budget(ws, me.role);
    if (!budget.messages.take(1)) {
      ws.close(4008, "Too many messages");
      return;
    }
    if (!budget.bytes.take(message.byteLength)) {
      ws.close(4009, "Too much data");
      return;
    }
    touch(ws, me);

    if (me.role === "player") {
      const host = this.host();
      if (!host) return;
      const out = new Uint8Array(ID_BYTES + message.byteLength);
      out.set(fromHex(me.id), 0);
      out.set(new Uint8Array(message), ID_BYTES);
      safeSend(host, out.buffer);
      return;
    }
    if (message.byteLength <= ID_BYTES) return;
    const to = toHex(new Uint8Array(message, 0, ID_BYTES));
    for (const p of this.ctx.getWebSockets(to)) safeSend(p, message.slice(ID_BYTES));
  }

  async webSocketClose(ws: WebSocket, code: number): Promise<void> {
    this.left(ws);
    try {
      ws.close(code === 1005 || code === 1006 ? 1000 : code, "Bye");
    } catch {
      // Already closed.
    }
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    this.left(ws);
  }

  // Closes sockets idle past IDLE_MS, then waits for the next one that could be.
  async alarm(): Promise<void> {
    const now = Date.now();
    let next = Infinity;
    for (const ws of this.ctx.getWebSockets()) {
      const seen = attachment(ws).seen;
      if (now - seen >= IDLE_MS) {
        try {
          ws.close(4002, "Idle");
        } catch {
          // Already closed.
        }
      } else {
        next = Math.min(next, seen + IDLE_MS);
      }
    }
    if (next !== Infinity) await this.ctx.storage.setAlarm(next);
  }

  private host(): WebSocket | undefined {
    return this.ctx.getWebSockets("host").find((ws) => ws.readyState === WebSocket.OPEN);
  }

  private freshId(): string {
    for (;;) {
      const id = toHex(crypto.getRandomValues(new Uint8Array(ID_BYTES)));
      if (this.ctx.getWebSockets(id).length === 0) return id;
    }
  }

  private budget(ws: WebSocket, role: Role) {
    let b = this.budgets.get(ws);
    if (!b) {
      b = { messages: new Bucket(BUDGETS[role].messages), bytes: new Bucket(BUDGETS[role].bytes) };
      this.budgets.set(ws, b);
    }
    return b;
  }

  // Tells the host a player left, or the players that the host left.
  private left(ws: WebSocket) {
    const me = attachment(ws);
    if (me.role === "player") {
      const host = this.host();
      if (host) safeSend(host, JSON.stringify({ leave: me.id }));
      return;
    }
    if (this.ctx.getWebSockets("host").some((s) => s !== ws && s.readyState === WebSocket.OPEN)) return;
    for (const p of this.ctx.getWebSockets("player")) safeSend(p, HOST_DOWN);
  }
}

function attachment(ws: WebSocket): Attachment {
  return ws.deserializeAttachment() as Attachment;
}

function touch(ws: WebSocket, a: Attachment) {
  const now = Date.now();
  if (now - a.seen < TOUCH_MS) return;
  ws.serializeAttachment({ ...a, seen: now } satisfies Attachment);
}

function safeSend(ws: WebSocket, data: string | ArrayBuffer) {
  try {
    ws.send(data);
  } catch {
    // Closing; its close handler tidies up.
  }
}

function toHex(bytes: Uint8Array): string {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

function fromHex(hex: string): Uint8Array {
  return Uint8Array.from(hex.match(/../g)!, (h) => parseInt(h, 16));
}
