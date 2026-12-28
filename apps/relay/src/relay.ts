// One Mac's relay (spec §3): its socket, its phones' sockets, and the hashes that say who may
// open them. It forwards `data` frames it cannot read, answers `offline` when the addressee
// is not connected, and stores no frame. Sockets are accepted through the Hibernation API,
// so an idle Mac connected all day costs no duration.
import { DurableObject } from "cloudflare:workers";

import { type APNsEnv, type Fetcher, type PushStatus, sendAlert } from "./apns";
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
/** Notifications one Mac may send a day, across its phones (spec §3). */
export const MAX_PUSHES_A_DAY = 2000;

type Attachment = { role: "mac" } | { role: "device"; id: string };

export class MacRelay extends DurableObject<APNsEnv> {
  /** How the objects reach APNs: `fetch`, or the tests' stand-in. */
  static apnsFetch: Fetcher | undefined;

  private tokens = BURST;
  private refilled = Date.now();

  constructor(ctx: DurableObjectState, env: APNsEnv) {
    super(ctx, env);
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
    // How many notifications went to APNs on each UTC day, for the daily cap.
    ctx.storage.sql.exec(
      `CREATE TABLE IF NOT EXISTS push_day (day TEXT PRIMARY KEY, count INTEGER NOT NULL)`,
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
    for (const old of this.openSockets(tags[0])) closeQuietly(old, CLOSE_REPLACED, "replaced");
    const pair = new WebSocketPair();
    this.ctx.acceptWebSocket(pair[1], tags);
    pair[1].serializeAttachment(attachment);
    this.touch(attachment);
    console.log(`open ${attachment.role}`);
    // Each side starts a fresh channel when the other's socket opens (the handshake's hello
    // comes from the Mac): the Mac hears of each phone, each phone of the Mac.
    if (attachment.role === "device") {
      if (this.newestSocket("mac")) {
        this.sendToMac(control(parseID(attachment.id)!, { type: "online", peer: attachment.id }));
      } else {
        // No Mac to say hello: the phone hears so at once rather than waiting.
        pair[1].send(
          control(MAC, { type: "offline", peer: toBase64URL(MAC), since: this.lastSeen(null) }),
        );
      }
    } else {
      for (const socket of this.openSockets()) {
        const other = socket.deserializeAttachment() as Attachment | null;
        if (other?.role !== "device") continue;
        pair[1].send(control(parseID(other.id)!, { type: "online", peer: other.id }));
        sendQuietly(socket, control(MAC, { type: "online", peer: toBase64URL(MAC) }));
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
    if (frame.kind === Kind.notify) return this.notify(ws, from, frame.peer, frame.body);
    if (from.role === "mac") {
      if (isMac(frame.peer)) return;
      const to = toBase64URL(frame.peer);
      const target = this.newestSocket(`device:${to}`);
      // The phone reads who it is from: the Mac.
      const sent =
        target &&
        sendQuietly(target, encodeFrame({ kind: Kind.data, peer: MAC, body: frame.body }));
      if (!sent)
        ws.send(control(frame.peer, { type: "offline", peer: to, since: this.lastSeen(to) }));
    } else {
      if (!isMac(frame.peer)) return; // A phone talks to its Mac only.
      const target = this.newestSocket("mac");
      const fromID = parseID(from.id)!;
      const sent =
        target &&
        sendQuietly(target, encodeFrame({ kind: Kind.data, peer: fromID, body: frame.body }));
      if (!sent)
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
      for (const socket of this.openSockets(`device:${device}`))
        closeQuietly(socket, CLOSE_REVOKED, "revoked");
      console.log("revoked a device");
    } else if (from.role === "device" && value.type === "register") {
      const token =
        typeof value.apnsToken === "string" && /^[0-9a-f]{64,200}$/.test(value.apnsToken)
          ? value.apnsToken
          : null;
      const environment = value.environment === "production" ? "production" : "development";
      if (!token) return;
      const { rowsWritten } = this.ctx.storage.sql.exec(
        `UPDATE device SET apns_token = ?, apns_environment = ? WHERE id = ? AND confirmed = 1`,
        token,
        environment,
        from.id,
      );
      // One install has one token: a row of this Mac's that still holds it is the same phone
      // paired before, whose alerts it could no longer open.
      if (rowsWritten > 0)
        this.ctx.storage.sql.exec(
          `UPDATE device SET apns_token = NULL WHERE apns_token = ? AND id <> ?`,
          token,
          from.id,
        );
    } else {
      ws.send(control(MAC, { type: "limited", reason: "not handled" }));
    }
  }

  /**
   * A notification from the Mac for one of its phones: a sealed alert and a collapse id the
   * relay cannot read, handed to APNs with a placeholder. The Mac hears how it went.
   */
  private async notify(
    ws: WebSocket,
    from: Attachment,
    peer: Uint8Array,
    body: Uint8Array,
  ): Promise<void> {
    if (from.role !== "mac" || isMac(peer)) {
      ws.send(control(MAC, { type: "limited", reason: "not handled" }));
      return;
    }
    let request: { collapse?: unknown; id?: unknown; sealed?: unknown };
    try {
      request = JSON.parse(new TextDecoder().decode(body));
    } catch {
      request = {};
    }
    const { collapse, id, sealed } = request;
    const device = toBase64URL(peer);
    // By its own id, so that the Mac knows which one to send again: several of one session's,
    // which share a collapse id, can be on their way at once.
    const tell = (status: PushStatus, retry = false) =>
      ws.send(
        control(peer, {
          type: "push",
          peer: device,
          status,
          ...(typeof id === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(id) ? { id } : {}),
          ...(retry ? { retry } : {}),
        }),
      );
    // Refused as a push, not `limited`: the Mac reads `limited` as a channel frame lost and
    // restarts every phone's channel, and a notification is no channel frame.
    if (
      typeof collapse !== "string" ||
      !/^[A-Za-z0-9_-]{1,64}$/.test(collapse) ||
      typeof sealed !== "string" ||
      !/^[A-Za-z0-9_-]{1,4000}$/.test(sealed)
    ) {
      return tell("refused");
    }
    const row = this.ctx.storage.sql
      .exec(
        `SELECT apns_token, apns_environment FROM device WHERE id = ? AND confirmed = 1`,
        device,
      )
      .toArray()[0];
    const token = row?.apns_token as string | null | undefined;
    if (!token) return tell("noToken");
    const day = new Date().toISOString().slice(0, 10);
    this.ctx.storage.sql.exec(`DELETE FROM push_day WHERE day <> ?`, day);
    const sent =
      (this.ctx.storage.sql.exec(`SELECT count FROM push_day WHERE day = ?`, day).toArray()[0]
        ?.count as number | undefined) ?? 0;
    if (sent >= MAX_PUSHES_A_DAY) return tell("limited");
    const outcome = await sendAlert(
      this.env,
      {
        token,
        environment: row?.apns_environment === "production" ? "production" : "development",
        collapse,
        sealed,
      },
      MacRelay.apnsFetch,
    );
    if (outcome.status !== "unavailable") {
      this.ctx.storage.sql.exec(
        `INSERT INTO push_day (day, count) VALUES (?, 1)
          ON CONFLICT(day) DO UPDATE SET count = count + 1`,
        day,
      );
    }
    if (outcome.clearToken) {
      // Only the token Apple refused: the phone may have registered a new one while the
      // request was out.
      this.ctx.storage.sql.exec(
        `UPDATE device SET apns_token = NULL WHERE id = ? AND apns_token = ?`,
        device,
        token,
      );
    }
    console.log(`push ${outcome.code}`);
    tell(outcome.status, outcome.retry);
  }

  override async webSocketClose(ws: WebSocket, code: number): Promise<void> {
    const from = ws.deserializeAttachment() as Attachment | null;
    if (from) this.touch(from);
    // The Mac went (asleep, quit, offline): each phone hears it now, not at its next frame.
    // Not when a new socket replaced it, which tells the phones `online` instead: a replaced
    // socket whose peer never answered the close can end late, with any code, beside the new one.
    if (
      from?.role === "mac" &&
      code !== CLOSE_REPLACED &&
      !this.openSockets("mac").some((socket) => socket !== ws)
    ) {
      for (const socket of this.openSockets()) {
        const other = socket.deserializeAttachment() as Attachment | null;
        if (other?.role === "device") {
          sendQuietly(
            socket,
            control(MAC, { type: "offline", peer: toBase64URL(MAC), since: Date.now() }),
          );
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
      for (const socket of this.openSockets(`device:${row.id as string}`)) {
        closeQuietly(socket, CLOSE_REVOKED, "not paired");
      }
    }
    this.ctx.storage.sql.exec(`DELETE FROM device WHERE confirmed = 0`);
  }

  private sendToMac(frame: Uint8Array): void {
    const mac = this.newestSocket("mac");
    if (mac) sendQuietly(mac, frame);
  }

  /**
   * The sockets of `tag` (every socket without one) that are still open. A socket the relay
   * closed stays listed, CLOSING, until its peer answers the close, and a peer gone with a
   * network change never does: sending to it throws, so it is no one's socket any more.
   */
  private openSockets(tag?: string): WebSocket[] {
    const sockets = tag === undefined ? this.ctx.getWebSockets() : this.ctx.getWebSockets(tag);
    return sockets.filter((socket) => socket.readyState === WebSocket.READY_STATE_OPEN);
  }

  /** The socket a frame for `tag` goes to: the open one accepted last. */
  private newestSocket(tag: string): WebSocket | undefined {
    return this.openSockets(tag).at(-1);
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

/**
 * Sends to another peer's socket, which may have died since it was picked: a failure there is
 * that peer's, never the sender's request or the accept that sends it. True when it went.
 */
function sendQuietly(socket: WebSocket, frame: Uint8Array): boolean {
  try {
    socket.send(frame);
    return true;
  } catch {
    return false;
  }
}

/** Closes another peer's socket, which may be closing already. */
function closeQuietly(socket: WebSocket, code: number, reason: string): void {
  try {
    socket.close(code, reason);
  } catch {
    // Already going: nothing more to do.
  }
}
