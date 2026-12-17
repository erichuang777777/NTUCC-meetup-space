import { createServer } from "node:http";
import handler from "../netlify/functions/portal-bridge-api.js";

// Local PostgREST serves /rpc directly; Supabase JS normally calls /rest/v1/rpc.
const fetchDirect = globalThis.fetch;
globalThis.fetch = ((input, init) => {
  const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
  const rest = new URL(process.env.SUPABASE_URL ?? "http://127.0.0.1");
  if (url.startsWith(rest.origin + "/rest/v1/"))
    return fetchDirect(url.replace("/rest/v1/", "/"), init);
  return fetchDirect(input, init);
}) as typeof fetch;

const server = createServer(async (incoming, outgoing) => {
  try {
    const chunks: Buffer[] = [];
    for await (const chunk of incoming) chunks.push(Buffer.from(chunk));
    const headers = new Headers();
    for (const [name, value] of Object.entries(incoming.headers)) {
      if (value !== undefined) headers.set(name, Array.isArray(value) ? value.join(",") : value);
    }
    const body = Buffer.concat(chunks);
    const request = new Request(`http://127.0.0.1:${process.env.PORT}${incoming.url}`, {
      method: incoming.method,
      headers,
      body: body.length ? body : undefined,
    });
    const response = await handler(request);
    if (response.status >= 400) console.error(response.status, await response.clone().text());
    outgoing.writeHead(response.status, Object.fromEntries(response.headers));
    outgoing.end(Buffer.from(await response.arrayBuffer()));
  } catch {
    outgoing.writeHead(500);
    outgoing.end();
  }
});

server.listen(Number(process.env.PORT), "127.0.0.1");
