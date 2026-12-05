// The relay's handlers and its Durable Object run inside workerd through
// @cloudflare/vitest-pool-workers, with the bindings wrangler.jsonc declares: the routing
// and the token checks are the code that decides who reads a Mac's sessions.
import { generateKeyPairSync } from "node:crypto";

import { cloudflareTest } from "@cloudflare/vitest-pool-workers";
import { defineConfig } from "vitest/config";

// A throwaway APNs key, made per run: the tests sign provider tokens with it and check them
// with its public half. No real key comes near the tests.
const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });

export default defineConfig({
  plugins: [
    cloudflareTest({
      wrangler: { configPath: "./wrangler.jsonc" },
      miniflare: {
        bindings: {
          APNS_KEY: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
          APNS_KEY_ID: "TESTKEY123",
          APNS_TEST_PUBLIC_KEY: publicKey.export({ type: "spki", format: "pem" }).toString(),
        },
      },
    }),
  ],
  test: { name: "relay", include: ["test/*.test.ts"], testTimeout: 10_000 },
});
