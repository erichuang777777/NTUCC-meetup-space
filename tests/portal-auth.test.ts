import test from "node:test";
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { verifyPortalEnvelope } from "../netlify/functions/shared/portal-auth.js";
import handler from "../netlify/functions/portal-bridge-api.js";

const { privateKey, publicKey } = generateKeyPairSync("ed25519");
const publicPem = publicKey.export({ type: "spki", format: "pem" }).toString();
const now = Date.now();
const path = "/api/v1/portal/events";
const body = JSON.stringify({ title: "測試活動" });

function signedRequest(checkedAt = Math.floor(now / 1000), version = 0) {
  const subject = Buffer.from(JSON.stringify({
    sub: "49d61fd3-9a67-4ac7-aafb-0dd78c6ad68f",
    name: "測試同仁",
    department: "研究部",
    role: "user",
    checked_at: checkedAt,
    version,
  })).toString("base64url");
  const timestamp = String(Math.floor(now / 1000));
  const nonce = "a".repeat(32);
  const signed = ["POST", path, createHash("sha256").update(body).digest("hex"), timestamp, nonce, subject].join("\n");
  return new Request("https://meetup.test" + path, {
    method: "POST",
    headers: {
      "X-Portal-Path": path,
      "X-Portal-Timestamp": timestamp,
      "X-Portal-Nonce": nonce,
      "X-Portal-Subject": subject,
      "X-Portal-Signature": sign(null, Buffer.from(signed), privateKey).toString("base64url"),
    },
  });
}

test("Portal signature binds body and fresh employee identity", () => {
  const envelope = verifyPortalEnvelope(signedRequest(), body, publicPem, now);
  assert.equal(envelope.actor.name, "測試同仁");
  assert.equal(envelope.actor.version, 0);
  assert.equal(envelope.path, path);
  assert.throws(() => verifyPortalEnvelope(signedRequest(), body + " ", publicPem, now));
  assert.throws(() => verifyPortalEnvelope(signedRequest(now / 1000 - 901), body, publicPem, now));
  assert.throws(() => verifyPortalEnvelope(signedRequest(Math.floor(now / 1000), -1), body, publicPem, now));
});

test("Portal signature rejects expired request", () => {
  assert.throws(() => verifyPortalEnvelope(signedRequest(), body, publicPem, now + 31_000));
});

test("service assertion is confined to its cancellation route", async () => {
  const previous = {
    key: process.env.PORTAL_PUBLIC_KEY_PEM,
    url: process.env.SUPABASE_URL,
    secret: process.env.SUPABASE_SERVICE_ROLE_KEY,
  };
  const oldFetch = globalThis.fetch;
  process.env.PORTAL_PUBLIC_KEY_PEM = publicPem;
  process.env.SUPABASE_URL = "https://supabase.test";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "test-secret";
  globalThis.fetch = async () => new Response("true", { headers: { "content-type": "application/json" } });
  try {
    const timestamp = String(Math.floor(Date.now() / 1000));
    const route = "/api/v1/portal/events";
    const subject = Buffer.from(JSON.stringify({
      sub: "00000000-0000-0000-0000-000000000000", name: "Portal 系統", department: "", role: "service", checked_at: Number(timestamp),
    })).toString("base64url");
    const nonce = "b".repeat(32);
    const message = ["GET", route, createHash("sha256").update("").digest("hex"), timestamp, nonce, subject].join("\n");
    const req = new Request("https://meetup.test" + route, { headers: {
      "X-Portal-Path": route, "X-Portal-Timestamp": timestamp, "X-Portal-Nonce": nonce,
      "X-Portal-Subject": subject, "X-Portal-Signature": sign(null, Buffer.from(message), privateKey).toString("base64url"),
    }});
    const response = await handler(req);
    assert.equal(response.status, 403);
    assert.equal((await response.json()).code, "SERVICE_PATH_REQUIRED");
  } finally {
    globalThis.fetch = oldFetch;
    if (previous.key === undefined) delete process.env.PORTAL_PUBLIC_KEY_PEM; else process.env.PORTAL_PUBLIC_KEY_PEM = previous.key;
    if (previous.url === undefined) delete process.env.SUPABASE_URL; else process.env.SUPABASE_URL = previous.url;
    if (previous.secret === undefined) delete process.env.SUPABASE_SERVICE_ROLE_KEY; else process.env.SUPABASE_SERVICE_ROLE_KEY = previous.secret;
  }
});
