// The frame DrakarRemote's `Frame` encodes (spec §3, §4): one version byte, one kind byte,
// a 16-byte peer, then a body the relay reads only for `control`.

export const VERSION = 1;
export const MAX_FRAME = 1 << 20;
export const HEADER = 2 + 16;

export const Kind = { data: 1, notify: 2, control: 3 } as const;
export type Kind = (typeof Kind)[keyof typeof Kind];

/** The all-zero peer: the Mac. */
export const MAC = new Uint8Array(16);

export interface Frame {
  kind: Kind;
  peer: Uint8Array;
  body: Uint8Array;
}

export const decodeFrame = (data: ArrayBuffer): Frame | null => {
  if (data.byteLength < HEADER || data.byteLength > MAX_FRAME) return null;
  const bytes = new Uint8Array(data);
  if (bytes[0] !== VERSION) return null;
  const kind = bytes[1] as Kind;
  if (kind !== Kind.data && kind !== Kind.notify && kind !== Kind.control) return null;
  return { kind, peer: bytes.slice(2, HEADER), body: bytes.slice(HEADER) };
};

export const encodeFrame = (frame: Frame): Uint8Array => {
  const out = new Uint8Array(HEADER + frame.body.byteLength);
  out[0] = VERSION;
  out[1] = frame.kind;
  out.set(frame.peer, 2);
  out.set(frame.body, HEADER);
  return out;
};

export const control = (peer: Uint8Array, value: Record<string, unknown>): Uint8Array =>
  encodeFrame({ kind: Kind.control, peer, body: new TextEncoder().encode(JSON.stringify(value)) });

export const isMac = (peer: Uint8Array): boolean => peer.every((byte) => byte === 0);

export const toBase64URL = (bytes: Uint8Array): string => {
  let text = "";
  for (const byte of bytes) text += String.fromCharCode(byte);
  return btoa(text).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

export const fromBase64URL = (text: string): Uint8Array | null => {
  if (!/^[A-Za-z0-9_-]*$/.test(text)) return null;
  const base64 = text.replace(/-/g, "+").replace(/_/g, "/");
  try {
    return Uint8Array.from(atob(base64 + "=".repeat((4 - (base64.length % 4)) % 4)), (c) =>
      c.charCodeAt(0),
    );
  } catch {
    return null;
  }
};

/** A 16-byte id from its base64url form, or null. */
export const parseID = (text: string | undefined): Uint8Array | null => {
  const bytes = text ? fromBase64URL(text) : null;
  return bytes && bytes.length === 16 ? bytes : null;
};

export const sha256 = async (text: string): Promise<string> =>
  toBase64URL(
    new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))),
  );

/** Constant time, so a token's hash is not guessed byte by byte from response times. */
export const sameText = (a: string, b: string): boolean => {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
};

export const sha256Bytes = async (bytes: Uint8Array): Promise<string> =>
  toBase64URL(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes)));
