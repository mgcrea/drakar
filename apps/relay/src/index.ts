// drakar-relay: the front door. It checks the path's shape and hands the upgrade to the Mac's
// Durable Object, which checks the token: the object holds the hashes. Spec §3.
import type { APNsEnv } from "./apns";
import { parseID } from "./frame";
import { MacRelay } from "./relay";

export { MacRelay };

export interface Env extends APNsEnv {
  RELAY: DurableObjectNamespace<MacRelay>;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/health") return Response.json({ ok: true });

    // /v1/mac/<macID>, /v1/device/<macID>/<deviceID>, /v1/claim/<macID>/<deviceID>
    const [, version, role, macText, deviceText, ...rest] = url.pathname.split("/");
    if (version !== "v1" || rest.length > 0) return new Response("not found", { status: 404 });
    const mac = parseID(macText);
    if (!mac) return new Response("not found", { status: 404 });
    const needsDevice = role === "device" || role === "claim";
    if (role !== "mac" && !needsDevice) return new Response("not found", { status: 404 });
    if (needsDevice ? !parseID(deviceText) : deviceText !== undefined) {
      return new Response("not found", { status: 404 });
    }
    if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") {
      return new Response("expected a WebSocket upgrade", { status: 426 });
    }
    return env.RELAY.get(env.RELAY.idFromName(macText!)).fetch(request);
  },
} satisfies ExportedHandler<Env>;
