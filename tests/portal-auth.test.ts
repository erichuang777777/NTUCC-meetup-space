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

test("external Meetup login cannot access Portal-only API", async () => {
  const oldKey = process.env.PORTAL_PUBLIC_KEY_PEM;
  process.env.PORTAL_PUBLIC_KEY_PEM = publicPem;
  try {
    const response = await handler(new Request("https://meetup.test/api/v1/portal/events", {
      headers: { Authorization: "Bearer external-member-token" },
    }));
    assert.equal(response.status, 401);
    assert.equal((await response.json()).code, "PORTAL_SIGNATURE_INVALID");
  } finally {
    if (oldKey === undefined) delete process.env.PORTAL_PUBLIC_KEY_PEM;
    else process.env.PORTAL_PUBLIC_KEY_PEM = oldKey;
  }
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
  const calls: { url: string; body: string }[] = [];
  globalThis.fetch = async (input, init) => {
    const url = input instanceof Request ? input.url : String(input);
    calls.push({ url, body: String(init?.body ?? "") });
    return new Response(url.includes("cancel_portal_future_registrations_versioned") ? "1" : "true", {
      headers: { "content-type": "application/json" },
    });
  };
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
    const cancelPath = "/api/v1/portal/internal/cancel-user";
    const target = "49d61fd3-9a67-4ac7-aafb-0dd78c6ad68f";
    const cancelBody = JSON.stringify({ user_id: target, min_version: 2 });
    const cancelNonce = "c".repeat(32);
    const cancelMessage = ["POST", cancelPath, createHash("sha256").update(cancelBody).digest("hex"),
      timestamp, cancelNonce, subject].join("\n");
    const cancelled = await handler(new Request("https://meetup.test" + cancelPath, {
      method: "POST", body: cancelBody, headers: {
        "X-Portal-Path": cancelPath, "X-Portal-Timestamp": timestamp, "X-Portal-Nonce": cancelNonce,
        "X-Portal-Subject": subject,
        "X-Portal-Signature": sign(null, Buffer.from(cancelMessage), privateKey).toString("base64url"),
      },
    }));
    assert.equal(cancelled.status, 200);
    assert.deepEqual(await cancelled.json(), { cancelled: 1 });
    const rpc = calls.find((call) => call.url.includes("cancel_portal_future_registrations_versioned"));
    assert.deepEqual(JSON.parse(rpc!.body), { p_user: target, p_min_version: 2 });
  } finally {
    globalThis.fetch = oldFetch;
    if (previous.key === undefined) delete process.env.PORTAL_PUBLIC_KEY_PEM; else process.env.PORTAL_PUBLIC_KEY_PEM = previous.key;
    if (previous.url === undefined) delete process.env.SUPABASE_URL; else process.env.SUPABASE_URL = previous.url;
    if (previous.secret === undefined) delete process.env.SUPABASE_SERVICE_ROLE_KEY; else process.env.SUPABASE_SERVICE_ROLE_KEY = previous.secret;
  }
});
