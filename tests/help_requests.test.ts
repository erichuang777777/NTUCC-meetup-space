import test from "node:test";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import handler from "../netlify/functions/help-requests-api.js";
import { clearFeatureCache } from "../netlify/functions/shared/features.js";

const P = "10000000-0000-4000-8000-000000000001",
  U = "20000000-0000-4000-8000-000000000001",
  RESP = "30000000-0000-4000-8000-000000000001";

test("help requests API: feature gate, auth, PII guard, RPC mapping", async () => {
  let flag = true,
    verified = true,
    rpcError: string | null = null;
  const calls: { path: string; method: string; body: any }[] = [];
  const backend = createServer(async (req, res) => {
    let text = "";
    for await (const c of req) text += c;
    const url = new URL(req.url!, "http://mock");
    let data: any;
    try {
      data = JSON.parse(text);
    } catch {
      data = text;
    }
    calls.push({ path: req.url!, method: req.method!, body: data });
    const send = (v: any, s = 200) => {
      res.statusCode = s;
      res.setHeader("Content-Type", "application/json");
      res.end(JSON.stringify(v));
    };
    if (url.pathname === "/rest/v1/rpc/is_feature_enabled") return send(flag);
    if (url.pathname === "/auth/v1/user")
      return send({ id: U, email: "a@b.c" });
    if (url.pathname === "/rest/v1/profiles")
      return send({ id: U, role: "member", passcode_verified: verified });
    if (url.pathname === "/rest/v1/user_api_tokens")
      return send(
        req.method === "PATCH" ? [] : { id: P, user_id: U, scopes: [] },
      );
    if (url.pathname === "/rest/v1/pii_override_logs") return send(null, 201);
    if (url.pathname.startsWith("/rest/v1/rpc/") && rpcError)
      return send({ message: rpcError }, 400);
    if (url.pathname.startsWith("/rest/v1/rpc/"))
      return send({ id: P, status: "open" });
    return send({ message: "Unexpected " + req.url }, 500);
  });
  await new Promise<void>((r) => backend.listen(0, "127.0.0.1", r));
  process.env.SUPABASE_URL = `http://127.0.0.1:${(backend.address() as any).port}`;
  process.env.SUPABASE_SERVICE_ROLE_KEY = "test-only";
  const call = (
    suffix: string,
    method: string,
    payload?: unknown,
    token = "jwt",
  ) => {
    clearFeatureCache();
    return handler(
      new Request("https://example.test/api/v1/help-requests" + suffix, {
        method,
        headers: token
          ? {
              Authorization: "Bearer " + token,
              "Content-Type": "application/json",
            }
          : {},
        ...(payload ? { body: JSON.stringify(payload) } : {}),
      }),
    );
  };
  const rpcCalls = (name: string) =>
    calls.filter((c) => c.path === "/rest/v1/rpc/" + name);
  const piiLogs = () =>
    calls.filter((c) => c.path.startsWith("/rest/v1/pii_override_logs")).length;
  const req = {
    title: "如何用 Python 串 API",
    body: "想自動化匯出報表，卡在登入驗證。",
    tags: ["Python", "API"],
    anonymous: true,
  };
  try {
    // flag off: 404 before auth, nothing reaches the DB
    flag = false;
    let r = await call("", "POST", req);
    assert.equal(r.status, 404);
    assert.equal((await r.json()).code, "FEATURE_DISABLED");
    assert.equal(rpcCalls("create_help_request").length, 0);
    flag = true;

    assert.equal((await call("", "POST", req, "")).status, 401);
    assert.equal((await call("", "POST", req, "ntucc_sk_x")).status, 403);
    assert.equal((await call("/not-a-uuid", "PUT", req)).status, 400);
    assert.equal((await call("", "GET")).status, 405);
    assert.equal((await call("/" + P, "POST", req)).status, 405);
    assert.equal((await call("/" + P + "/bogus", "POST", {})).status, 404);
    assert.equal((await call("/" + P + "/resolve", "GET")).status, 405);
    verified = false;
    assert.equal((await call("", "POST", req)).status, 403);
    verified = true;

    // strict validation
    for (const bad of [
      { ...req, requester_id: U },
      { ...req, status: "resolved" },
      { ...req, title: "" },
      { ...req, title: "字".repeat(121) },
      { ...req, body: "字".repeat(2001) },
      { ...req, tags: [] },
      { ...req, tags: ["x".repeat(21)] },
      { ...req, anonymous: "yes" },
    ])
      assert.equal((await call("", "POST", bad)).status, 400);
    assert.equal(rpcCalls("create_help_request").length, 0);

    // create: actor comes from the token, never the body
    r = await call("", "POST", req);
    assert.equal(r.status, 201);
    let sent = rpcCalls("create_help_request").at(-1)!.body;
    assert.equal(sent.p_actor, U);
    assert.equal(sent.p_anonymous, true);
    assert.deepEqual(sent.p_tags, ["Python", "API"]);
    assert.equal(sent.p_skip_pii, false);

    // update
    r = await call("/" + P, "PUT", req);
    assert.equal(r.status, 200);
    sent = rpcCalls("update_help_request").at(-1)!.body;
    assert.equal(sent.p_id, P);
    assert.equal(sent.p_actor, U);

    // respond / resolve / close
    r = await call("/" + P + "/responses", "POST", { body: "先看 OAuth" });
    assert.equal(r.status, 201);
    sent = rpcCalls("respond_to_help_request").at(-1)!.body;
    assert.equal(sent.p_request, P);
    assert.equal(sent.p_actor, U);
    r = await call("/" + P + "/resolve", "POST", {
      helpful_response_id: RESP,
      resolved_note: "解決了",
    });
    assert.equal(r.status, 200);
    sent = rpcCalls("resolve_help_request").at(-1)!.body;
    assert.equal(sent.p_helpful, RESP);
    assert.equal(sent.p_note, "解決了");
    assert.equal(
      (await call("/" + P + "/resolve", "POST", { helpful_response_id: "x" }))
        .status,
      400,
    );
    r = await call("/" + P + "/close", "POST");
    assert.equal(r.status, 200);
    assert.equal(rpcCalls("close_help_request").at(-1)!.body.p_actor, U);

    // PII: 422 unless forced; forced is logged and tells the DB to skip its (non-overridable) check
    const pii = { ...req, body: "病歷號 12345678 的個案" };
    const before = rpcCalls("create_help_request").length;
    r = await call("", "POST", pii);
    assert.equal(r.status, 422);
    assert.equal((await r.json()).code, "PII_DETECTED");
    assert.equal(rpcCalls("create_help_request").length, before);
    assert.equal(piiLogs(), 0);
    r = await call("", "POST", { ...pii, force_override: true });
    assert.equal(r.status, 201);
    assert.equal(piiLogs(), 1);
    assert.equal(rpcCalls("create_help_request").at(-1)!.body.p_skip_pii, true);
    // responses and resolution notes are guarded too
    r = await call("/" + P + "/responses", "POST", { body: "A123456789" });
    assert.equal(r.status, 422);
    r = await call("/" + P + "/resolve", "POST", {
      resolved_note: "A123456789",
    });
    assert.equal(r.status, 422);
    r = await call("/" + P + "/responses", "POST", {
      body: "A123456789",
      force_override: true,
    });
    assert.equal(r.status, 201);
    assert.equal(piiLogs(), 2);

    // RPC errors map to stable codes
    for (const [msg, status] of [
      ["NOT_OPEN", 409],
      ["RESPONSE_LIMIT", 409],
      ["REQUEST_NOT_FOUND", 404],
      ["RESPONSE_NOT_FOUND", 404],
      ["MEMBER_REQUIRED", 403],
      ["BLOCKED", 403],
      ["CANNOT_RESPOND_OWN", 403],
      ["RATE_LIMITED", 429],
      ["INVALID_TAGS", 400],
      ["PII_DETECTED", 422],
    ] as const) {
      rpcError = msg;
      r = await call("/" + P, "PUT", req);
      assert.equal(r.status, status, msg);
      assert.equal((await r.json()).code, msg);
    }
    rpcError = "boom internal detail";
    r = await call("/" + P + "/close", "POST");
    assert.equal(r.status, 400);
    assert.equal((await r.json()).code, "DATABASE_ERROR");
    rpcError = null;

    const notif = readFileSync("public/features/notifications.ts", "utf8");
    assert.match(notif, /type: "help_request_match"/);
    assert.match(notif, /type: "help_response"/);
  } finally {
    await new Promise((r) => backend.close(r));
  }
});
