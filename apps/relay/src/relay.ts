// One Mac's relay (spec §3): its socket, its phones' sockets, and the hashes that say who may
// open them. It forwards `data` frames it cannot read, answers `offline` when the addressee
// is not connected, and stores no frame. Sockets are accepted through the Hibernation API,
// so an idle Mac connected all day costs no duration.
import { DurableObject } from "cloudflare:workers";

import {
  control,
  decodeFrame,
  encodeFrame,
  fromBase64URL,
  isMac,
  Kind,
  MAC,
  MAX_FRAME,
  parseID,
  sameText,
  sha256,
  sha256Bytes,
  toBase64URL,
} from "./frame";

/** How many phones one Mac may pair. */
export const MAX_DEVICES = 8;
/** Frames a Mac and its phones may send, sustained, per second; and the burst above it. */
export const RATE = 50;
export const BURST = 200;
/** WebSocket close codes the apps read. */
export const CLOSE_REVOKED = 4001;
export const CLOSE_REPLACED = 4002;

type Attachment = { role: "mac" } | { role: "device"; id: string };

export class MacRelay extends DurableObject {
  private tokens = BURST;
  private refilled = Date.now();

  constructor(ctx: DurableObjectState, env: unknown) {
    super(ctx, env as never);
    ctx.storage.sql.exec(
      `CREATE TABLE IF NOT EXISTS mac (token_hash TEXT NOT NULL, last_seen INTEGER)`,
    );
    ctx.storage.sql.exec(
      `CREATE TABLE IF NOT EXISTS device (id TEXT PRIMARY KEY, token_hash TEXT NOT NULL,
        apns_token TEXT, apns_environment TEXT, created INTEGER NOT NULL, last_seen INTEGER)`,
    );
    ctx.storage.sql.exec(
      `CREATE TABLE IF NOT EXISTS claim (hash TEXT NOT NULL, expires INTEGER NOT NULL)`,
    );
    // A phone that claimed is pending (0) until the Mac confirms it (1): only confirmed phones
    // count toward MAX_DEVICES, and pending ones go with the next pairing. Rows from before
    // the column existed were accepted pairings, so it defaults to 1 for them.
    const columns = ctx.storage.sql
      .exec(`PRAGMA table_info(device)`)
      .toArray()
      .map((row) => row.name);
    if (!columns.includes("confirmed")) {
      ctx.storage.sql.exec(`ALTER TABLE device ADD COLUMN confirmed INTEGER NOT NULL DEFAULT 1`);
    }
    // Answered by the runtime without waking the object: the apps' keepalive.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  override async fetch(request: Request): Promise<Response> {
    const [, , role, , deviceText] = new URL(request.url).pathname.split("/");
    const token = request.headers.get("authorization")?.match(/^Bearer (\S+)$/)?.[1];
    if (!token) return new Response("no", { status: 401 });

    if (role === "mac") {
      const row = this.ctx.storage.sql.exec(`SELECT token_hash FROM mac`).toArray()[0];
      const hash = await sha256(token);
      if (!row) {
        // The Mac's first connection sets its token: its id is unguessable, so nobody
        // else knows where to knock first.
        this.ctx.storage.sql.exec(
          `INSERT INTO mac (token_hash, last_seen) VALUES (?, ?)`,
          hash,
          Date.now(),
        );
      } else if (!sameText(row.token_hash as string, hash)) {
        return new Response("no", { status: 401 });
      }
      return this.accept({ role: "mac" }, ["mac"]);
    }

    const device = deviceText!;
    if (role === "device") {
      const row = this.ctx.storage.sql
        .exec(`SELECT token_hash FROM device WHERE id = ?`, device)
        .toArray()[0];
      if (!row || !sameText(row.token_hash as string, await sha256(token))) {
        return new Response("no", { status: 401 });
      }
      return this.accept({ role: "device", id: device }, [`device:${device}`]);
    }

    // A claim: the bearer is the claim token, the device's own token comes beside it.
    const claimBytes = fromBase64URL(token);
    const deviceToken = request.headers.get("x-drakar-device-token");
    if (!claimBytes || !deviceToken || deviceToken.length < 32)
      return new Response("no", { status: 401 });
    const now = Date.now();
    this.ctx.storage.sql.exec(`DELETE FROM claim WHERE expires < ?`, now);
    const claim = this.ctx.storage.sql.exec(`SELECT hash FROM claim`).toArray()[0];
    if (!claim || !sameText(claim.hash as string, await sha256Bytes(claimBytes))) {
      return new Response("no", { status: 401 });
    }
    const count = this.ctx.storage.sql
      .exec(`SELECT COUNT(*) AS n FROM device WHERE confirmed = 1`)
      .one().n as number;
    const known =
      this.ctx.storage.sql.exec(`SELECT 1 FROM device WHERE id = ?`, device).toArray().length > 0;
    if (known) return new Response("that device is already paired", { status: 409 });
    if (count >= MAX_DEVICES) return new Response("too many devices", { status: 403 });
    this.ctx.storage.sql.exec(`DELETE FROM claim`);
    this.ctx.storage.sql.exec(
      `INSERT INTO device (id, token_hash, created, last_seen, confirmed) VALUES (?, ?, ?, ?, 0)`,
      device,
      await sha256(deviceToken),
      now,
      now,
    );
    console.log(`claimed: devices ${count + 1}`);
    const response = this.accept({ role: "device", id: device }, [`device:${device}`]);
    this.sendToMac(control(parseID(device)!, { type: "claimed", device }));
    return response;
  }

  private accept(attachment: Attachment, tags: string[]): Response {
    // One socket per side: a new one replaces the old, as a reconnect after a network change.
    for (const old of this.ctx.getWebSockets(tags[0])) old.close(CLOSE_REPLACED, "replaced");
    const pair = new WebSocketPair();
    this.ctx.acceptWebSocket(pair[1], tags);
    pair[1].serializeAttachment(attachment);
    this.touch(attachment);
    console.log(`open ${attachment.role}`);
    // Each side starts a fresh channel when the other's socket opens (the handshake's hello
    // comes from the Mac): the Mac hears of each phone, each phone of the Mac.
    if (attachment.role === "device") {
      if (this.ctx.getWebSockets("mac").length > 0) {
        this.sendToMac(control(parseID(attachment.id)!, { type: "online", peer: attachment.id }));
      } else {
        // No Mac to say hello: the phone hears so at once rather than waiting.
        pair[1].send(
          control(MAC, { type: "offline", peer: toBase64URL(MAC), since: this.lastSeen(null) }),
        );
      }
    } else {
      for (const socket of this.ctx.getWebSockets()) {
        const other = socket.deserializeAttachment() as Attachment | null;
        if (other?.role !== "device") continue;
        pair[1].send(control(parseID(other.id)!, { type: "online", peer: other.id }));
        socket.send(control(MAC, { type: "online", peer: toBase64URL(MAC) }));
      }
    }
    return new Response(null, { status: 101, webSocket: pair[0] });
  }

  override async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const from = ws.deserializeAttachment() as Attachment;
    if (typeof message === "string") return; // Only "ping", answered by the runtime.
    if (!this.take()) {
      ws.send(control(MAC, { type: "limited", reason: "rate" }));
      return;
    }
    if (message.byteLength > MAX_FRAME) {
      ws.send(control(MAC, { type: "limited", reason: "frame too large" }));
      return;
    }
    const frame = decodeFrame(message);
    if (!frame) {
      ws.send(control(MAC, { type: "limited", reason: "malformed" }));
      return;
    }
    this.touch(from);
    if (frame.kind === Kind.control) return this.handleControl(ws, from, frame.body);
    if (frame.kind === Kind.notify) {
      ws.send(control(MAC, { type: "limited", reason: "notifications arrive in a later version" }));
      return;
    }
    if (from.role === "mac") {
      if (isMac(frame.peer)) return;
      const to = toBase64URL(frame.peer);
      const target = this.ctx.getWebSockets(`device:${to}`)[0];
      // The phone reads who it is from: the Mac.
      if (target) target.send(encodeFrame({ kind: Kind.data, peer: MAC, body: frame.body }));
      else ws.send(control(frame.peer, { type: "offline", peer: to, since: this.lastSeen(to) }));
    } else {
      if (!isMac(frame.peer)) return; // A phone talks to its Mac only.
      const target = this.ctx.getWebSockets("mac")[0];
      const fromID = parseID(from.id)!;
      if (target) target.send(encodeFrame({ kind: Kind.data, peer: fromID, body: frame.body }));
      else
        ws.send(
          control(MAC, { type: "offline", peer: toBase64URL(MAC), since: this.lastSeen(null) }),
        );
    }
  }

  private handleControl(ws: WebSocket, from: Attachment, body: Uint8Array): void {
    let value: Record<string, unknown>;
    try {
      value = JSON.parse(new TextDecoder().decode(body));
    } catch {
      return;
    }
    if (from.role === "mac" && value.type === "expect") {
      const hash = typeof value.claimHash === "string" ? value.claimHash : null;
      const expires =
        typeof value.expires === "number" ? Math.min(value.expires, Date.now() + 15 * 60_000) : 0;
      if (!hash || expires <= Date.now()) return;
      this.ctx.storage.sql.exec(`DELETE FROM claim`);
      this.dropPending();
      this.ctx.storage.sql.exec(`INSERT INTO claim (hash, expires) VALUES (?, ?)`, hash, expires);
    } else if (from.role === "mac" && value.type === "confirm") {
      const device =
        typeof value.device === "string" && parseID(value.device) ? value.device : null;
      if (device) this.ctx.storage.sql.exec(`UPDATE device SET confirmed = 1 WHERE id = ?`, device);
    } else if (from.role === "mac" && value.type === "withdraw") {
      this.ctx.storage.sql.exec(`DELETE FROM claim`);
      this.dropPending();
    } else if (from.role === "mac" && value.type === "revoke") {
      const device =
        typeof value.device === "string" && parseID(value.device) ? value.device : null;
      if (!device) return;
      this.ctx.storage.sql.exec(`DELETE FROM device WHERE id = ?`, device);
      for (const socket of this.ctx.getWebSockets(`device:${device}`))
        socket.close(CLOSE_REVOKED, "revoked");
      console.log("revoked a device");
    } else if (from.role === "device" && value.type === "register") {
      const token =
        typeof value.apnsToken === "string" && /^[0-9a-f]{64,200}$/.test(value.apnsToken)
          ? value.apnsToken
          : null;
      const environment = value.environment === "production" ? "production" : "development";
      if (!token) return;
      this.ctx.storage.sql.exec(
        `UPDATE device SET apns_token = ?, apns_environment = ? WHERE id = ?`,
        token,
        environment,
        from.id,
      );
    } else {
      ws.send(control(MAC, { type: "limited", reason: "not handled" }));
    }
  }

  override async webSocketClose(ws: WebSocket, code: number): Promise<void> {
    const from = ws.deserializeAttachment() as Attachment | null;
    if (from) this.touch(from);
    // The Mac went (asleep, quit, offline): each phone hears it now, not at its next frame.
    // Not when a new socket replaced it, which tells the phones `online` instead.
    if (
      from?.role === "mac" &&
      code !== CLOSE_REPLACED &&
      this.ctx.getWebSockets("mac").length <= 1
    ) {
      for (const socket of this.ctx.getWebSockets()) {
        const other = socket.deserializeAttachment() as Attachment | null;
        if (other?.role === "device") {
          socket.send(control(MAC, { type: "offline", peer: toBase64URL(MAC), since: Date.now() }));
        }
      }
    }
    console.log(`close ${from?.role ?? "?"} ${code}`);
  }

  override async webSocketError(ws: WebSocket): Promise<void> {
    const from = ws.deserializeAttachment() as Attachment | null;
    console.log(`error ${from?.role ?? "?"}`);
  }

  /** Phones that claimed and were never confirmed: forgotten, their sockets closed. */
  private dropPending(): void {
    const pending = this.ctx.storage.sql
      .exec(`SELECT id FROM device WHERE confirmed = 0`)
      .toArray();
    for (const row of pending) {
      for (const socket of this.ctx.getWebSockets(`device:${row.id as string}`)) {
        socket.close(CLOSE_REVOKED, "not paired");
      }
    }
    this.ctx.storage.sql.exec(`DELETE FROM device WHERE confirmed = 0`);
  }

  private sendToMac(frame: Uint8Array): void {
    this.ctx.getWebSockets("mac")[0]?.send(frame);
  }

  private touch(who: Attachment): void {
    if (who.role === "mac") this.ctx.storage.sql.exec(`UPDATE mac SET last_seen = ?`, Date.now());
    else
      this.ctx.storage.sql.exec(`UPDATE device SET last_seen = ? WHERE id = ?`, Date.now(), who.id);
  }

  /** When the Mac (`null`) or a device was last connected or heard from. */
  private lastSeen(device: string | null): number | undefined {
    const row =
      device === null
        ? this.ctx.storage.sql.exec(`SELECT last_seen FROM mac`).toArray()[0]
        : this.ctx.storage.sql
            .exec(`SELECT last_seen FROM device WHERE id = ?`, device)
            .toArray()[0];
    return (row?.last_seen as number | null) ?? undefined;
  }

  /** A token bucket over every frame of this Mac's sockets, reset when the object wakes. */
  private take(): boolean {
    const now = Date.now();
    this.tokens = Math.min(BURST, this.tokens + ((now - this.refilled) / 1000) * RATE);
    this.refilled = now;
    if (this.tokens < 1) return false;
    this.tokens -= 1;
    return true;
  }
}
