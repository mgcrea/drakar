// The relay's handlers and its Durable Object run inside workerd through
// @cloudflare/vitest-pool-workers, with the bindings wrangler.jsonc declares: the routing
// and the token checks are the code that decides who reads a Mac's sessions.
import { cloudflareTest } from "@cloudflare/vitest-pool-workers";
import { defineConfig } from "vitest/config";

export default defineConfig({
  plugins: [cloudflareTest({ wrangler: { configPath: "./wrangler.jsonc" } })],
  test: { name: "relay", include: ["test/*.test.ts"], testTimeout: 10_000 },
});
