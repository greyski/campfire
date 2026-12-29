// Pokes a running relay and checks routing, notes and limits.
// Usage: node smoke.mjs [ws://127.0.0.1:8787]
const base = process.argv[2] ?? "ws://127.0.0.1:8787";
const http = base.replace(/^ws/, "http");
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
let failures = 0;
const check = (ok, what) => {
  console.log(`${ok ? "ok  " : "FAIL"} ${what}`);
  if (!ok) failures++;
};

let n = 0;
const freshRoom = () => (Date.now().toString(16) + (n++).toString(16)).padStart(16, "0").repeat(4);

const open = (room, role) => {
  const ws = new WebSocket(`${base}/r/${room}?role=${role}`);
  ws.binaryType = "arraybuffer";
  ws.notes = [];
  ws.data = [];
  ws.closed = new Promise((r) => ws.addEventListener("close", (e) => r(e.code)));
  ws.onmessage = (e) => (typeof e.data === "string" ? ws.notes.push(JSON.parse(e.data)) : ws.data.push(new Uint8Array(e.data)));
  return new Promise((r, j) => {
    ws.onopen = () => r(ws);
    ws.onerror = () => j(new Error(`${role} failed to connect`));
  });
};
const hex = (b) => Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
const bytes = (...xs) => new Uint8Array(xs);

// Routing between one host and two players.
{
  const room = freshRoom();
  const host = await open(room, "host");
  const a = await open(room, "player");
  const b = await open(room, "player");
  await wait(200);
  const joins = host.notes.filter((x) => x.join).map((x) => x.join);
  check(joins.length === 2 && joins.every((j) => /^[0-9a-f]{8}$/.test(j)), "host hears each player join with an id");
  check(a.notes.some((x) => x.host === "up") && b.notes.some((x) => x.host === "up"), "players hear the host is up");

  a.send(bytes(1, 2, 3));
  await wait(150);
  const got = host.data.at(-1);
  check(got && hex(got.slice(0, 4)) === joins[0] && hex(got.slice(4)) === "010203", "player message reaches the host tagged with its id");

  const toB = new Uint8Array([...Buffer.from(joins[1], "hex"), 9, 9]);
  host.send(toB);
  await wait(150);
  check(b.data.length === 1 && hex(b.data[0]) === "0909", "host message reaches only the addressed player");
  check(a.data.length === 0, "other players don't see it");

  a.close();
  await wait(200);
  check(host.notes.some((x) => x.leave === joins[0]), "host hears a player leave");

  host.close();
  await wait(200);
  check(b.notes.some((x) => x.host === "down"), "players hear the host leave");

  const host2 = await open(room, "host");
  await wait(200);
  check(host2.notes.some((x) => x.join === joins[1]), "a returning host hears who's still there");
  check(b.notes.filter((x) => x.host === "up").length === 2, "players hear the host come back");
  b.close();
  host2.close();
}

// A new host replaces the old one.
{
  const room = freshRoom();
  const h1 = await open(room, "host");
  await open(room, "host");
  // Locally the close frame can lag until the room hibernates (~10 s).
  const code = await Promise.race([h1.closed, wait(20000)]);
  check(code === 4000, `old host closed with 4000 (${code})`);
}

// Text from clients is refused.
{
  const room = freshRoom();
  const p = await open(room, "player");
  p.send("hello");
  check((await Promise.race([p.closed, wait(1000)])) === 1003, "text frames close with 1003");
}

// Bad requests.
{
  const r = await fetch(`${http}/r/nothex?role=host`);
  check(r.status === 400, "bad room is 400");
  const r2 = await fetch(`${http}/r/${freshRoom()}?role=host`);
  check(r2.status === 426, "plain GET is 426");
}

console.log(failures ? `${failures} failed` : "all passed");
process.exit(failures ? 1 : 0);
