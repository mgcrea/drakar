// Drakar for iPhone's notifications through APNs (spec §7). The relay holds the team's key and
// signs its own provider token; it sends Apple a placeholder and the alert the Mac sealed for
// the phone, which only the phone's notification extension opens.

import { toBase64URL } from "./frame";

/** What this file reads of the Worker's environment. No key: a self-hosted relay. */
export interface APNsEnv {
  APNS_KEY?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID: string;
  APNS_TOPIC: string;
}

/** How a notification went, as `control {type: "push"}` tells the Mac. */
export type PushStatus = "sent" | "noToken" | "limited" | "refused" | "unavailable";

export interface Push {
  token: string;
  environment: "development" | "production";
  collapse: string;
  sealed: string;
}

export interface Outcome {
  status: PushStatus;
  /** APNs' HTTP status, 0 when it was never asked. */
  code: number;
  /** APNs says the token is gone: the relay forgets it. */
  clearToken: boolean;
  /** Worth sending again in a while: APNs was busy, failing or out of reach. */
  retry: boolean;
}

export type Fetcher = (input: string, init: RequestInit) => Promise<Response>;

/** Apple takes a provider token for an hour, and refuses one remade too often: 50 minutes. */
export const TOKEN_LIFETIME = 50 * 60_000;
/** The most APNs takes for an alert's payload. */
export const MAX_PAYLOAD = 4096;
/** How long APNs keeps trying a phone it cannot reach: a request an hour old is stale. */
export const EXPIRATION_SECONDS = 60 * 60;

/** What the phone sees when its extension cannot open the alert. */
export const PLACEHOLDER = { title: "Drakar", body: "A session needs you." };

const HOSTS = {
  development: "https://api.sandbox.push.apple.com",
  production: "https://api.push.apple.com",
} as const;

let cached: { keyID: string; token: string; made: number } | null = null;

/** Forget the cached provider token: after APNs refused it, and between tests. */
export const resetProviderToken = (): void => {
  cached = null;
};

const json64 = (value: unknown): string =>
  toBase64URL(new TextEncoder().encode(JSON.stringify(value)));

/** The DER inside a PEM's armour. */
export const pemBody = (pem: string): Uint8Array => {
  const text = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
};

/**
 * The ES256 provider token APNs authenticates the relay with, made from the team's key and
 * kept for 50 minutes. Shared by every Mac's object in this isolate, so a busy relay does not
 * remake it per Mac.
 */
export const providerToken = async (env: APNsEnv, now = Date.now()): Promise<string | null> => {
  if (!env.APNS_KEY || !env.APNS_KEY_ID) return null;
  if (cached && cached.keyID === env.APNS_KEY_ID && now - cached.made < TOKEN_LIFETIME) {
    return cached.token;
  }
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemBody(env.APNS_KEY),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const signing = `${json64({ alg: "ES256", kid: env.APNS_KEY_ID })}.${json64({
    iss: env.APNS_TEAM_ID,
    iat: Math.floor(now / 1000),
  })}`;
  // WebCrypto signs ECDSA as r ‖ s, which is what a JWT's ES256 wants.
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    new TextEncoder().encode(signing),
  );
  const token = `${signing}.${toBase64URL(new Uint8Array(signature))}`;
  cached = { keyID: env.APNS_KEY_ID, token, made: now };
  return token;
};

/** The payload APNs gets: the placeholder in clear, the sealed alert beside it. */
export const payload = (sealed: string): string =>
  JSON.stringify({
    aps: { alert: PLACEHOLDER, sound: "default", "mutable-content": 1 },
    d: sealed,
  });

/** Sends one alert to one phone, retrying once when APNs says the provider token expired. */
export const sendAlert = async (
  env: APNsEnv,
  push: Push,
  fetcher: Fetcher = (input, init) => fetch(input, init),
  now = Date.now(),
): Promise<Outcome> => {
  const body = payload(push.sealed);
  if (new TextEncoder().encode(body).byteLength > MAX_PAYLOAD) {
    return { status: "refused", code: 0, clearToken: false, retry: false };
  }
  for (let attempt = 0; attempt < 2; attempt++) {
    const token = await providerToken(env, now);
    if (!token) return { status: "unavailable", code: 0, clearToken: false, retry: false };
    let response: Response;
    try {
      response = await fetcher(`${HOSTS[push.environment]}/3/device/${push.token}`, {
        method: "POST",
        headers: {
          authorization: `bearer ${token}`,
          "apns-topic": env.APNS_TOPIC,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "apns-expiration": String(Math.floor(now / 1000) + EXPIRATION_SECONDS),
          "apns-collapse-id": push.collapse,
          "content-type": "application/json",
        },
        body,
      });
    } catch {
      return { status: "refused", code: 0, clearToken: false, retry: true };
    }
    if (response.status === 200)
      return { status: "sent", code: 200, clearToken: false, retry: false };
    const reason = await reasonOf(response);
    if (response.status === 403 && reason === "ExpiredProviderToken" && attempt === 0) {
      resetProviderToken();
      continue;
    }
    const gone =
      response.status === 410 ||
      (response.status === 400 &&
        (reason === "BadDeviceToken" || reason === "DeviceTokenNotForTopic"));
    return gone
      ? { status: "noToken", code: response.status, clearToken: true, retry: false }
      : {
          status: "refused",
          code: response.status,
          clearToken: false,
          retry: response.status === 429 || response.status >= 500,
        };
  }
  return { status: "refused", code: 403, clearToken: false, retry: false };
};

const reasonOf = async (response: Response): Promise<string | null> => {
  try {
    const value = (await response.json()) as { reason?: unknown };
    return typeof value.reason === "string" ? value.reason : null;
  } catch {
    return null;
  }
};
