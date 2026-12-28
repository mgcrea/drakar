// The APNs sender on its own: the provider token Apple checks, the request's shape, and what
// each of Apple's answers means for the phone's token. Spec §7; phase 3 plan, Task 2.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";

import {
  type APNsEnv,
  EXPIRATION_SECONDS,
  type Fetcher,
  payload,
  pemBody,
  PLACEHOLDER,
  providerToken,
  type Push,
  resetProviderToken,
  sendAlert,
  TOKEN_LIFETIME,
} from "../src/apns";

const apns = env as unknown as APNsEnv & { APNS_TEST_PUBLIC_KEY: string };

const push: Push = {
  token: "ab".repeat(32),
  environment: "development",
  collapse: "Y29sbGFwc2UtaWQtZm9yLWEtc2Vzc2lvbg",
  sealed: "c2VhbGVkLWJ5LXRoZS1tYWM",
};

interface Sent {
  url: string;
  init: RequestInit;
}

/** A stand-in for APNs answering each request in turn. */
const apple = (...answers: Array<[number, string?]>) => {
  const sent: Sent[] = [];
  const fetcher: Fetcher = async (url, init) => {
    sent.push({ url, init });
    const [status, reason] = answers[Math.min(sent.length - 1, answers.length - 1)]!;
    return new Response(reason ? JSON.stringify({ reason }) : null, { status });
  };
  return { sent, fetcher };
};

const decode = (part: string) => JSON.parse(atob(part.replace(/-/g, "+").replace(/_/g, "/")));

const verifies = async (token: string): Promise<boolean> => {
  const [header, claims, signature] = token.split(".");
  const key = await crypto.subtle.importKey(
    "spki",
    pemBody(apns.APNS_TEST_PUBLIC_KEY),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["verify"],
  );
  const bytes = Uint8Array.from(atob(signature!.replace(/-/g, "+").replace(/_/g, "/")), (c) =>
    c.charCodeAt(0),
  );
  return crypto.subtle.verify(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    bytes,
    new TextEncoder().encode(`${header}.${claims}`),
  );
};

/** An APNs that cannot be reached. */
const unreachable: Fetcher = async () => {
  throw new Error("network");
};

beforeEach(() => resetProviderToken());

describe("the provider token", () => {
  it("is an ES256 JWT from the team's key that the key's public half verifies", async () => {
    const now = 1_800_000_000_000;
    const token = (await providerToken(apns, now))!;
    const [header, claims] = token.split(".");
    expect(decode(header!)).toEqual({ alg: "ES256", kid: "TESTKEY123" });
    expect(decode(claims!)).toEqual({ iss: "75QE9PRT3V", iat: now / 1000 });
    expect(await verifies(token)).toBe(true);
  });

  it("is kept for 50 minutes, then remade", async () => {
    const now = 1_800_000_000_000;
    const first = await providerToken(apns, now);
    expect(await providerToken(apns, now + TOKEN_LIFETIME - 1)).toBe(first);
    expect(await providerToken(apns, now + TOKEN_LIFETIME)).not.toBe(first);
  });

  it("is not made without the key: a self-hosted relay", async () => {
    expect(await providerToken({ ...apns, APNS_KEY: undefined })).toBeNull();
    const { sent, fetcher } = apple([200]);
    expect(await sendAlert({ ...apns, APNS_KEY: undefined }, push, fetcher)).toEqual({
      status: "unavailable",
      code: 0,
      clearToken: false,
      retry: false,
    });
    expect(sent).toHaveLength(0);
  });
});

describe("the request", () => {
  it("goes to the phone's environment with Apple's headers and only the placeholder in clear", async () => {
    const now = 1_800_000_000_000;
    const { sent, fetcher } = apple([200]);
    expect((await sendAlert(apns, push, fetcher, now)).status).toBe("sent");
    expect(await sendAlert(apns, { ...push, environment: "production" }, fetcher, now)).toEqual({
      status: "sent",
      code: 200,
      clearToken: false,
      retry: false,
    });
    expect(sent[0]!.url).toBe(`https://api.sandbox.push.apple.com/3/device/${push.token}`);
    expect(sent[1]!.url).toBe(`https://api.push.apple.com/3/device/${push.token}`);
    const headers = sent[0]!.init.headers as Record<string, string>;
    expect(headers["apns-topic"]).toBe("io.mgcrea.Drakar.mobile");
    expect(headers["apns-push-type"]).toBe("alert");
    expect(headers["apns-priority"]).toBe("10");
    expect(headers["apns-collapse-id"]).toBe(push.collapse);
    expect(headers["apns-expiration"]).toBe(String(now / 1000 + EXPIRATION_SECONDS));
    expect(await verifies(headers.authorization!.replace(/^bearer /, ""))).toBe(true);
    expect(JSON.parse(sent[0]!.init.body as string)).toEqual({
      aps: { alert: PLACEHOLDER, sound: "default", "mutable-content": 1 },
      d: push.sealed,
    });
  });

  it("refuses a payload over APNs's 4 KB without asking Apple", async () => {
    const { sent, fetcher } = apple([200]);
    const sealed = "a".repeat(4096);
    expect(new TextEncoder().encode(payload(sealed)).byteLength).toBeGreaterThan(4096);
    expect((await sendAlert(apns, { ...push, sealed }, fetcher)).status).toBe("refused");
    expect(sent).toHaveLength(0);
  });
});

describe("Apple's answers", () => {
  it("forgets a token Apple says is gone", async () => {
    for (const answer of [
      [410, "Unregistered"],
      [400, "BadDeviceToken"],
      [400, "DeviceTokenNotForTopic"],
    ] as const) {
      const { fetcher } = apple([answer[0], answer[1]]);
      expect(await sendAlert(apns, push, fetcher)).toEqual({
        status: "noToken",
        code: answer[0],
        clearToken: true,
        retry: false,
      });
    }
  });

  it("remakes an expired provider token and tries once more", async () => {
    const { sent, fetcher } = apple([403, "ExpiredProviderToken"], [200]);
    expect((await sendAlert(apns, push, fetcher)).status).toBe("sent");
    expect(sent).toHaveLength(2);
    const { sent: twice, fetcher: always } = apple([403, "ExpiredProviderToken"]);
    expect((await sendAlert(apns, push, always)).status).toBe("refused");
    expect(twice).toHaveLength(2);
  });

  it("keeps the token on anything else, and says whether to try again", async () => {
    for (const [code, reason, retry] of [
      [429, "TooManyRequests", true],
      [500, "InternalServerError", true],
      [503, "ServiceUnavailable", true],
      [400, "BadTopic", false],
      [403, "InvalidProviderToken", false],
    ] as const) {
      const { fetcher } = apple([code, reason]);
      expect(await sendAlert(apns, push, fetcher)).toEqual({
        status: "refused",
        code,
        clearToken: false,
        retry,
      });
    }
    expect(await sendAlert(apns, push, unreachable)).toEqual({
      status: "refused",
      code: 0,
      clearToken: false,
      retry: true,
    });
  });
});
