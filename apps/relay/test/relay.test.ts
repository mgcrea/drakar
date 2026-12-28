// The relay as the apps meet it: WebSockets through the Worker's front door into the Mac's
// Durable Object. What it must never do: let in a wrong token, deliver to the wrong peer,
// queue a frame, or keep a revoked phone. Spec §3; plan Task 6.
import { env, runInDurableObject } from "cloudflare:test";
import { afterEach, describe, expect, it } from "vitest";

import { type Fetcher, resetProviderToken } from "../src/apns";
import {
  control,
  decodeFrame,
  encodeFrame,
  Kind,
  MAC,
  MAX_FRAME,
  sha256Bytes,
  toBase64URL,
} from "../src/frame";
import worker from "../src/index";
import { CLOSE_REVOKED, MacRelay, MAX_DEVICES, MAX_PUSHES_A_DAY } from "../src/relay";

const randomID = (): Uint8Array => crypto.getRandomValues(new Uint8Array(16));
const randomToken = (): string => toBase64URL(crypto.getRandomValues(new Uint8Array(32)));

interface Peer {
  ws: WebSocket;
  frames: Uint8Array[];
  closed: { code: number } | null;
  next: () => Promise<Uint8Array>;
}

const connect = async (path: string, token: string, headers: Record<string, string> = {}) => {
  const response = await worker.fetch(
    new Request(`https://relay.test${path}`, {
      headers: { upgrade: "websocket", authorization: `Bearer ${token}`, ...headers },
    }),
    env,
  );
  return response;
};

const peer = (response: Response): Peer => {
  const ws = response.webSocket!;
  ws.accept();
  const frames: Uint8Array[] = [];
  const state: Peer = {
    ws,
    frames,
    closed: null,
    next: async () => {
      for (let i = 0; i < 100 && frames.length === 0; i++)
        await new Promise((r) => setTimeout(r, 10));
      const frame = frames.shift();
      if (!frame) throw new Error("no frame came");
      return frame;
    },
  };
  // workerd's test client hands binary frames over as Blobs; the apps get bytes.
  ws.addEventListener("message", (event) => {
    const data = event.data as ArrayBuffer | Blob;
    if (data instanceof Blob)
      void data.arrayBuffer().then((buffer) => frames.push(new Uint8Array(buffer)));
    else frames.push(new Uint8Array(data));
  });
  ws.addEventListener("close", (event) => {
    state.closed = { code: event.code };
  });
  return state;
};

const settle = () => new Promise((r) => setTimeout(r, 50));

const controlBody = (frame: Uint8Array) =>
  JSON.parse(new TextDecoder().decode(decodeFrame(frame.buffer as ArrayBuffer)!.body));

/** A Mac connected, and a phone paired to it through a claim. */
const pairedMac = async () => {
  const macID = toBase64URL(randomID());
  const macToken = randomToken();
  const mac = peer(await connect(`/v1/mac/${macID}`, macToken));
  const claim = crypto.getRandomValues(new Uint8Array(32));
  mac.ws.send(
    control(MAC, {
      type: "expect",
      claimHash: await sha256Bytes(claim),
      expires: Date.now() + 60_000,
    }),
  );
  await settle();
  const deviceBytes = randomID();
  const device = toBase64URL(deviceBytes);
  const deviceToken = randomToken();
  const phone = peer(
    await connect(`/v1/claim/${macID}/${device}`, toBase64URL(claim), {
      "x-drakar-device-token": deviceToken,
    }),
  );
  // The phone's socket opened (online), and it came through a claim (claimed).
  const told = [controlBody(await mac.next()), controlBody(await mac.next())];
  expect(told).toContainEqual({ type: "claimed", device });
  expect(told).toContainEqual({ type: "online", peer: device });
  // The Mac accepted the phone's sealed request.
  mac.ws.send(control(MAC, { type: "confirm", device }));
  await settle();
  return { macID, macToken, mac, device, deviceBytes, deviceToken, phone };
};

describe("the front door", () => {
  it("answers /health and refuses every other shape", async () => {
    const health = await worker.fetch(new Request("https://relay.test/health"), env);
    expect(await health.json()).toEqual({ ok: true });
    const id = toBase64URL(randomID());
    for (const path of [
      "/",
      "/v2/mac/" + id,
      "/v1/mac/short",
      `/v1/mac/${id}/extra`,
      `/v1/device/${id}`,
      `/v1/other/${id}`,
    ]) {
      expect((await connect(path, "t")).status, path).toBe(404);
    }
    const plain = await worker.fetch(new Request(`https://relay.test/v1/mac/${id}`), env);
    expect(plain.status).toBe(426);
  });
});

describe("tokens", () => {
  it("takes the Mac's first token, then only that one", async () => {
    const macID = toBase64URL(randomID());
    const token = randomToken();
    expect((await connect(`/v1/mac/${macID}`, token)).status).toBe(101);
    expect((await connect(`/v1/mac/${macID}`, randomToken())).status).toBe(401);
    expect((await connect(`/v1/mac/${macID}`, token)).status).toBe(101);
  });

  it("lets a phone in only with its own token, after its claim", async () => {
    const { macID, device, deviceToken } = await pairedMac();
    expect((await connect(`/v1/device/${macID}/${device}`, randomToken())).status).toBe(401);
    expect(
      (await connect(`/v1/device/${macID}/${toBase64URL(randomID())}`, deviceToken)).status,
    ).toBe(401);
    expect((await connect(`/v1/device/${macID}/${device}`, deviceToken)).status).toBe(101);
  });

  it("takes a claim once, never after it expires, never with the wrong token", async () => {
    const macID = toBase64URL(randomID());
    const mac = peer(await connect(`/v1/mac/${macID}`, randomToken()));
    const claim = crypto.getRandomValues(new Uint8Array(32));
    const claimPath = () => `/v1/claim/${macID}/${toBase64URL(randomID())}`;
    const headers = { "x-drakar-device-token": randomToken() };

    // Nothing expected yet.
    expect((await connect(claimPath(), toBase64URL(claim), headers)).status).toBe(401);
    mac.ws.send(
      control(MAC, {
        type: "expect",
        claimHash: await sha256Bytes(claim),
        expires: Date.now() + 60_000,
      }),
    );
    await settle();
    expect(
      (await connect(claimPath(), toBase64URL(crypto.getRandomValues(new Uint8Array(32))), headers))
        .status,
    ).toBe(401);
    expect((await connect(claimPath(), toBase64URL(claim), headers)).status).toBe(101);
    // Burnt.
    expect((await connect(claimPath(), toBase64URL(claim), headers)).status).toBe(401);

    // Expired.
    mac.ws.send(
      control(MAC, {
        type: "expect",
        claimHash: await sha256Bytes(claim),
        expires: Date.now() + 60_000,
      }),
    );
    await settle();
    const stub = env.RELAY.get(env.RELAY.idFromName(macID));
    await runInDurableObject(stub, (_, state) => {
      state.storage.sql.exec(`UPDATE claim SET expires = ?`, Date.now() - 1);
    });
    expect((await connect(claimPath(), toBase64URL(claim), headers)).status).toBe(401);
  });

  it("lets a claim the Mac never confirmed use no slot, and drops it with the next pairing", async () => {
    const { macID, mac } = await pairedMac();
    const claimOnce = async () => {
      const claim = crypto.getRandomValues(new Uint8Array(32));
      mac.ws.send(
        control(MAC, {
          type: "expect",
          claimHash: await sha256Bytes(claim),
          expires: Date.now() + 60_000,
        }),
      );
      await settle();
      const id = toBase64URL(randomID());
      const token = randomToken();
      const response = await connect(`/v1/claim/${macID}/${id}`, toBase64URL(claim), {
        "x-drakar-device-token": token,
      });
      return {
        status: response.status,
        id,
        token,
        socket: response.status === 101 ? peer(response) : null,
      };
    };
    let last = await claimOnce();
    for (let i = 0; i < 12; i++) {
      last = await claimOnce();
      expect(last.status, `claim ${i}`).toBe(101);
    }
    // The next pairing dropped the one before: its socket closed, its token refused.
    await claimOnce();
    await settle();
    expect(last.socket!.closed?.code).toBe(CLOSE_REVOKED);
    expect((await connect(`/v1/device/${macID}/${last.id}`, last.token)).status).toBe(401);
  });

  it("drops a pending phone and the claim on withdraw", async () => {
    const { macID, mac } = await pairedMac();
    const claim = crypto.getRandomValues(new Uint8Array(32));
    mac.ws.send(
      control(MAC, {
        type: "expect",
        claimHash: await sha256Bytes(claim),
        expires: Date.now() + 60_000,
      }),
    );
    await settle();
    mac.ws.send(control(MAC, { type: "withdraw" }));
    await settle();
    const response = await connect(
      `/v1/claim/${macID}/${toBase64URL(randomID())}`,
      toBase64URL(claim),
      {
        "x-drakar-device-token": randomToken(),
      },
    );
    expect(response.status).toBe(401);
  });

  it("refuses a phone past the eighth", async () => {
    const { macID, mac } = await pairedMac();
    for (let count = 1; count <= MAX_DEVICES; count++) {
      const claim = crypto.getRandomValues(new Uint8Array(32));
      mac.ws.send(
        control(MAC, {
          type: "expect",
          claimHash: await sha256Bytes(claim),
          expires: Date.now() + 60_000,
        }),
      );
      await settle();
      const status = (
        await connect(`/v1/claim/${macID}/${toBase64URL(randomID())}`, toBase64URL(claim), {
          "x-drakar-device-token": randomToken(),
        })
      ).status;
      expect(status, `device ${count + 1}`).toBe(count < MAX_DEVICES ? 101 : 403);
      // The Mac confirms each, so they take their slots.
      let claimed;
      for (let i = 0; i < 50 && status === 101 && !claimed; i++) {
        claimed = mac.frames.map(controlBody).find((body) => body.type === "claimed");
        if (!claimed) await new Promise((r) => setTimeout(r, 10));
      }
      if (claimed) mac.ws.send(control(MAC, { type: "confirm", device: claimed.device }));
      await settle();
      mac.frames.length = 0;
    }
  });
});

describe("routing", () => {
  it("carries data both ways, naming the sender, body untouched", async () => {
    const { mac, phone, deviceBytes } = await pairedMac();
    const toPhone = new Uint8Array([9, 8, 7]);
    mac.ws.send(encodeFrame({ kind: Kind.data, peer: deviceBytes, body: toPhone }));
    const atPhone = decodeFrame((await phone.next()).buffer as ArrayBuffer)!;
    expect(atPhone.kind).toBe(Kind.data);
    expect([...atPhone.peer]).toEqual([...MAC]);
    expect([...atPhone.body]).toEqual([9, 8, 7]);

    phone.ws.send(encodeFrame({ kind: Kind.data, peer: MAC, body: new Uint8Array([1, 2]) }));
    const atMac = decodeFrame((await mac.next()).buffer as ArrayBuffer)!;
    expect([...atMac.peer]).toEqual([...deviceBytes]);
    expect([...atMac.body]).toEqual([1, 2]);
  });

  it("never lets a phone address another phone", async () => {
    const { macID, mac, phone, deviceBytes } = await pairedMac();
    phone.ws.send(encodeFrame({ kind: Kind.data, peer: deviceBytes, body: new Uint8Array([1]) }));
    await settle();
    expect(mac.frames).toHaveLength(0);
    expect(phone.frames).toHaveLength(0);
    expect(macID).toBeTruthy();
  });

  it("answers offline, and keeps nothing for later", async () => {
    const { macID, mac, phone, device, deviceBytes, deviceToken } = await pairedMac();
    phone.ws.close(1000, "bye");
    await settle();
    mac.ws.send(encodeFrame({ kind: Kind.data, peer: deviceBytes, body: new Uint8Array([5]) }));
    const offline = controlBody(await mac.next());
    expect(offline.type).toBe("offline");
    expect(offline.peer).toBe(device);
    expect(typeof offline.since).toBe("number");

    const back = peer(await connect(`/v1/device/${macID}/${device}`, deviceToken));
    await settle();
    expect(back.frames).toHaveLength(0);

    mac.ws.close(1000, "bye");
    await settle();
    back.ws.send(encodeFrame({ kind: Kind.data, peer: MAC, body: new Uint8Array([1]) }));
    expect(controlBody(await back.next()).type).toBe("offline");
  });

  it("drops a frame over 1 MiB, saying so", async () => {
    const { mac, phone, deviceBytes } = await pairedMac();
    mac.ws.send(
      encodeFrame({ kind: Kind.data, peer: deviceBytes, body: new Uint8Array(MAX_FRAME) }),
    );
    expect(controlBody(await mac.next())).toEqual({ type: "limited", reason: "frame too large" });
    await settle();
    expect(phone.frames).toHaveLength(0);
  });
});

// Notifications: the Mac's alerts and a stand-in for Apple.
const sealed = "c2VhbGVkLWJ5LXRoZS1tYWM";
const collapse = "Y29sbGFwc2UtaWQ";
const alertID = "0E1F2A3B-alert";
const notify = (body: unknown) =>
  new TextEncoder().encode(typeof body === "string" ? body : JSON.stringify(body));

/** APNs answering `status` (and a reason) to every request, the requests kept. */
const apple = (status = 200, reason?: string) => {
  const sent: Array<{ url: string; init: RequestInit }> = [];
  const fetcher: Fetcher = async (url, init) => {
    sent.push({ url, init });
    return new Response(reason ? JSON.stringify({ reason }) : null, { status });
  };
  MacRelay.apnsFetch = fetcher;
  return sent;
};

/** A paired phone that registered `token` for notifications. */
const registered = async (token = "cd".repeat(32), environment = "production") => {
  const paired = await pairedMac();
  paired.phone.ws.send(control(MAC, { type: "register", apnsToken: token, environment }));
  await settle();
  return paired;
};

const tokenOf = async (macID: string, device: string) =>
  runInDurableObject(
    env.RELAY.get(env.RELAY.idFromName(macID)),
    (_, state) =>
      state.storage.sql.exec(`SELECT apns_token FROM device WHERE id = ?`, device).one().apns_token,
  );

describe("notifications", () => {
  afterEach(() => {
    MacRelay.apnsFetch = undefined;
    resetProviderToken();
  });

  it("hands the sealed alert to APNs for the phone's token, and tells the Mac", async () => {
    const sent = apple();
    const { mac, device, deviceBytes, phone } = await registered();
    mac.ws.send(
      encodeFrame({
        kind: Kind.notify,
        peer: deviceBytes,
        body: notify({ collapse, id: alertID, sealed }),
      }),
    );
    expect(controlBody(await mac.next())).toEqual({
      type: "push",
      peer: device,
      status: "sent",
      id: alertID,
    });
    expect(sent).toHaveLength(1);
    expect(sent[0]!.url).toBe(`https://api.push.apple.com/3/device/${"cd".repeat(32)}`);
    expect((sent[0]!.init.headers as Record<string, string>)["apns-collapse-id"]).toBe(collapse);
    expect(JSON.parse(sent[0]!.init.body as string).d).toBe(sealed);
    // The phone's socket carries nothing of it: the notification goes through Apple.
    await settle();
    expect(phone.frames).toHaveLength(0);
  });

  it("says noToken for a phone that never registered, without asking Apple", async () => {
    const sent = apple();
    const { mac, device, deviceBytes } = await pairedMac();
    mac.ws.send(
      encodeFrame({
        kind: Kind.notify,
        peer: deviceBytes,
        body: notify({ collapse, id: alertID, sealed }),
      }),
    );
    expect(controlBody(await mac.next())).toEqual({
      type: "push",
      peer: device,
      status: "noToken",
      id: alertID,
    });
    expect(sent).toHaveLength(0);
  });

  it("names the alert to send again when Apple is busy", async () => {
    apple(503, "ServiceUnavailable");
    const { mac, device, deviceBytes } = await registered();
    mac.ws.send(
      encodeFrame({
        kind: Kind.notify,
        peer: deviceBytes,
        body: notify({ collapse, id: alertID, sealed }),
      }),
    );
    expect(controlBody(await mac.next())).toEqual({
      type: "push",
      peer: device,
      status: "refused",
      id: alertID,
      retry: true,
    });
  });

  it("forgets a token Apple says is gone", async () => {
    apple(410, "Unregistered");
    const { macID, mac, device, deviceBytes } = await registered();
    mac.ws.send(
      encodeFrame({
        kind: Kind.notify,
        peer: deviceBytes,
        body: notify({ collapse, id: alertID, sealed }),
      }),
    );
    expect(controlBody(await mac.next()).status).toBe("noToken");
    expect(await tokenOf(macID, device)).toBeNull();
  });

  it("takes a notification from the Mac only, and well formed", async () => {
    const sent = apple();
    const { mac, phone, deviceBytes } = await registered();
    phone.ws.send(
      encodeFrame({
        kind: Kind.notify,
        peer: MAC,
        body: notify({ collapse, id: alertID, sealed }),
      }),
    );
    expect(controlBody(await phone.next())).toEqual({ type: "limited", reason: "not handled" });
    for (const body of ["{", { collapse: "has space", sealed }, { collapse, sealed: 4 }]) {
      mac.ws.send(encodeFrame({ kind: Kind.notify, peer: deviceBytes, body: notify(body) }));
      expect(controlBody(await mac.next())).toMatchObject({ type: "push", status: "refused" });
    }
    // An id it would not repeat back, or none, as an older Mac sends, is not named.
    for (const id of [undefined, "has space", 7]) {
      mac.ws.send(
        encodeFrame({
          kind: Kind.notify,
          peer: deviceBytes,
          body: notify({ collapse, id, sealed: 4 }),
        }),
      );
      expect(controlBody(await mac.next())).not.toHaveProperty("id");
    }
    expect(sent).toHaveLength(0);
  });

  it("stops at the day's cap", async () => {
    const sent = apple();
    const { macID, mac, deviceBytes } = await registered();
    await runInDurableObject(env.RELAY.get(env.RELAY.idFromName(macID)), (_, state) => {
      state.storage.sql.exec(
        `INSERT INTO push_day (day, count) VALUES (?, ?)`,
        new Date().toISOString().slice(0, 10),
        MAX_PUSHES_A_DAY,
      );
    });
    mac.ws.send(
      encodeFrame({
        kind: Kind.notify,
        peer: deviceBytes,
        body: notify({ collapse, id: alertID, sealed }),
      }),
    );
    expect(controlBody(await mac.next()).status).toBe("limited");
    expect(sent).toHaveLength(0);
  });

  it("moves a token to the phone row that registers it last", async () => {
    // The same iPhone paired again with this Mac (a new device id, the same APNs token):
    // the old row would get every alert too, sealed for a key the phone no longer has.
    const token = "cd".repeat(32);
    const { macID, mac, device: old } = await registered(token);
    const claim = crypto.getRandomValues(new Uint8Array(32));
    mac.ws.send(
      control(MAC, {
        type: "expect",
        claimHash: await sha256Bytes(claim),
        expires: Date.now() + 60_000,
      }),
    );
    await settle();
    const device = toBase64URL(randomID());
    const again = peer(
      await connect(`/v1/claim/${macID}/${device}`, toBase64URL(claim), {
        "x-drakar-device-token": randomToken(),
      }),
    );
    mac.ws.send(control(MAC, { type: "confirm", device }));
    await settle();
    again.ws.send(control(MAC, { type: "register", apnsToken: token, environment: "production" }));
    await settle();
    expect(await tokenOf(macID, device)).toBe(token);
    expect(await tokenOf(macID, old)).toBeNull();
  });

  it("ignores a register from a phone the Mac has not confirmed", async () => {
    const { macID, mac } = await pairedMac();
    const claim = crypto.getRandomValues(new Uint8Array(32));
    mac.ws.send(
      control(MAC, {
        type: "expect",
        claimHash: await sha256Bytes(claim),
        expires: Date.now() + 60_000,
      }),
    );
    await settle();
    const device = toBase64URL(randomID());
    const pending = peer(
      await connect(`/v1/claim/${macID}/${device}`, toBase64URL(claim), {
        "x-drakar-device-token": randomToken(),
      }),
    );
    pending.ws.send(
      control(MAC, { type: "register", apnsToken: "ef".repeat(32), environment: "development" }),
    );
    await settle();
    expect(await tokenOf(macID, device)).toBeNull();
  });
});

describe("online", () => {
  it("tells the Mac of a phone's socket, and a phone of the Mac's", async () => {
    const { macID, macToken, mac, phone, device } = await pairedMac();
    mac.ws.close(1000, "bye");
    await settle();
    const again = peer(await connect(`/v1/mac/${macID}`, macToken));
    expect(controlBody(await again.next())).toEqual({ type: "online", peer: device });
    // The Mac's close told the phone it went; its new socket, that it is back.
    expect(controlBody(await phone.next()).type).toBe("offline");
    expect(controlBody(await phone.next())).toEqual({ type: "online", peer: toBase64URL(MAC) });
  });
});

describe("offline", () => {
  it("tells the phones at once when the Mac's socket closes", async () => {
    const { mac, phone } = await pairedMac();
    mac.ws.close(1000, "sleep");
    const told = controlBody(await phone.next());
    expect(told.type).toBe("offline");
    expect(told.peer).toBe(toBase64URL(MAC));
  });
});

describe("a phone with no Mac", () => {
  it("hears at once that the Mac is offline", async () => {
    const { macID, mac, phone, device, deviceToken } = await pairedMac();
    phone.ws.close(1000, "bye");
    mac.ws.close(1000, "sleep");
    await settle();
    const back = peer(await connect(`/v1/device/${macID}/${device}`, deviceToken));
    expect(controlBody(await back.next()).type).toBe("offline");
  });
});

describe("revoke", () => {
  it("closes the phone's socket and refuses it after", async () => {
    const { macID, mac, phone, device, deviceToken } = await pairedMac();
    mac.ws.send(control(MAC, { type: "revoke", device }));
    await settle();
    expect(phone.closed?.code).toBe(CLOSE_REVOKED);
    expect((await connect(`/v1/device/${macID}/${device}`, deviceToken)).status).toBe(401);
  });

  it("takes a revoke from the Mac only", async () => {
    const { macID, phone, device, deviceToken } = await pairedMac();
    phone.ws.send(control(MAC, { type: "revoke", device }));
    await settle();
    expect((await connect(`/v1/device/${macID}/${device}`, deviceToken)).status).toBe(101);
  });
});

describe("storage", () => {
  it("keeps hashes, never a token or a frame", async () => {
    const { macID, macToken, mac, phone, deviceBytes, deviceToken } = await pairedMac();
    mac.ws.send(
      encodeFrame({
        kind: Kind.data,
        peer: deviceBytes,
        body: new TextEncoder().encode("secret text"),
      }),
    );
    await phone.next();
    phone.ws.send(
      control(MAC, { type: "register", apnsToken: "ab".repeat(32), environment: "development" }),
    );
    await settle();
    const stub = env.RELAY.get(env.RELAY.idFromName(macID));
    const dump = await runInDurableObject(stub, (_, state) =>
      JSON.stringify(
        ["mac", "device", "claim"].map((table) =>
          state.storage.sql.exec(`SELECT * FROM ${table}`).toArray(),
        ),
      ),
    );
    expect(dump).not.toContain(macToken);
    expect(dump).not.toContain(deviceToken);
    expect(dump).not.toContain("secret text");
    expect(dump).toContain("ab".repeat(32));
  });
});

// After a network change the peer opens a new socket and the relay closes the old one; a peer
// that is gone never answers that close, so the old socket stays listed, CLOSING, ahead of the
// new one. A socket whose client never calls accept() is that peer: it never reads the close.
/** A new socket for the Mac whose client is gone, then the Mac's real reconnect. */
const macBehindDeadSocket = async (macID: string, macToken: string) => {
  const dead = await connect(`/v1/mac/${macID}`, macToken);
  expect(dead.status).toBe(101);
  await settle();
  const mac = peer(await connect(`/v1/mac/${macID}`, macToken));
  await settle();
  return mac;
};

const macStates = (macID: string) =>
  runInDurableObject(env.RELAY.get(env.RELAY.idFromName(macID)), (_, state) =>
    state.getWebSockets("mac").map((socket) => socket.readyState),
  );

describe("a replaced socket that never answered the close", () => {
  it("is still listed, closing, ahead of the new one", async () => {
    const { macID, macToken } = await pairedMac();
    await macBehindDeadSocket(macID, macToken);
    expect(await macStates(macID)).toEqual([WebSocket.CLOSING, WebSocket.OPEN]);
  });

  it("does not take a phone's frame meant for the Mac's new socket", async () => {
    const { macID, macToken, phone, deviceBytes } = await pairedMac();
    const mac = await macBehindDeadSocket(macID, macToken);
    mac.frames.length = 0;
    phone.ws.send(encodeFrame({ kind: Kind.data, peer: MAC, body: new Uint8Array([4, 2]) }));
    const atMac = decodeFrame((await mac.next()).buffer as ArrayBuffer)!;
    expect(atMac.kind).toBe(Kind.data);
    expect([...atMac.peer]).toEqual([...deviceBytes]);
    expect([...atMac.body]).toEqual([4, 2]);
  });

  it("lets a phone reconnect and the Mac's new socket hear it", async () => {
    const { macID, macToken, device, deviceToken } = await pairedMac();
    const mac = await macBehindDeadSocket(macID, macToken);
    mac.frames.length = 0;
    const response = await connect(`/v1/device/${macID}/${device}`, deviceToken);
    expect(response.status).toBe(101);
    const back = peer(response);
    expect(controlBody(await mac.next())).toEqual({ type: "online", peer: device });
    await settle();
    expect(back.frames.map(controlBody)).not.toContainEqual(
      expect.objectContaining({ type: "offline" }),
    );
  });

  it("lets the Mac reconnect again past it", async () => {
    const { macID, macToken, device } = await pairedMac();
    await macBehindDeadSocket(macID, macToken);
    const again = await connect(`/v1/mac/${macID}`, macToken);
    expect(again.status).toBe(101);
    expect(controlBody(await peer(again).next())).toEqual({ type: "online", peer: device });
  });

  it("does not take the Mac's frame meant for a phone's new socket, nor fail the Mac's reconnect", async () => {
    const { macID, macToken, mac, device, deviceBytes, deviceToken } = await pairedMac();
    expect((await connect(`/v1/device/${macID}/${device}`, deviceToken)).status).toBe(101);
    await settle();
    const phone = peer(await connect(`/v1/device/${macID}/${device}`, deviceToken));
    await settle();
    mac.ws.send(encodeFrame({ kind: Kind.data, peer: deviceBytes, body: new Uint8Array([7]) }));
    const atPhone = decodeFrame((await phone.next()).buffer as ArrayBuffer)!;
    expect([...atPhone.body]).toEqual([7]);

    // The Mac's own reconnect walks every phone socket, the dead one too.
    phone.frames.length = 0;
    const again = await connect(`/v1/mac/${macID}`, macToken);
    expect(again.status).toBe(101);
    expect(controlBody(await peer(again).next())).toEqual({ type: "online", peer: device });
    expect(controlBody(await phone.next())).toEqual({ type: "online", peer: toBase64URL(MAC) });
  });

  it("does not hide that the Mac's new socket went", async () => {
    const { macID, macToken, phone } = await pairedMac();
    const mac = await macBehindDeadSocket(macID, macToken);
    phone.frames.length = 0;
    mac.ws.close(1000, "sleep");
    const told = controlBody(await phone.next());
    expect(told.type).toBe("offline");
    expect(told.peer).toBe(toBase64URL(MAC));
  });

  it("does not announce the Mac offline when it finally goes, a newer Mac socket open", async () => {
    const { macID, macToken, phone } = await pairedMac();
    await macBehindDeadSocket(macID, macToken);
    phone.frames.length = 0;
    // The dead socket's end arrives at last, as an abnormal close rather than the 4002 echo.
    await runInDurableObject(env.RELAY.get(env.RELAY.idFromName(macID)), async (relay, state) => {
      const dead = state.getWebSockets("mac").find((s) => s.readyState !== WebSocket.OPEN)!;
      await (relay as MacRelay).webSocketClose(dead, 1006);
    });
    await settle();
    expect(phone.frames.map(controlBody)).not.toContainEqual(
      expect.objectContaining({ type: "offline" }),
    );
  });
});
