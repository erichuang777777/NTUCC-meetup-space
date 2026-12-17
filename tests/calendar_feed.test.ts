import test from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import handler, {
  clearFeedLimiter,
} from "../netlify/functions/calendar-feed.js";
import { clearFeatureCache } from "../netlify/functions/shared/features.js";
import {
  feedCalendar,
  hashFeedToken,
  newFeedToken,
  type FeedRow,
} from "../netlify/functions/shared/calendar-feed.js";

const U = "20000000-0000-4000-8000-000000000001";
const row = (o: Partial<FeedRow>): FeedRow => ({
  event_id: "e1000000-0000-4000-8000-000000000001",
  title: "活動",
  location: "會議室",
  starts_at: "2030-01-01T02:00:00Z",
  ends_at: "2030-01-01T03:00:00Z",
  updated_at: "2029-12-01T00:00:00Z",
  sequence: 2,
  state: "registered",
  ...o,
});

test("feed builder: own data only, waitlist TENTATIVE, cancelled bumps sequence", () => {
  const ics = feedCalendar(
    [
      row({}),
      row({
        event_id: "e1000000-0000-4000-8000-000000000002",
        state: "waitlisted",
        title: "候補活動",
      }),
      row({
        event_id: "e1000000-0000-4000-8000-000000000003",
        state: "cancelled",
      }),
    ],
    "https://x.test",
  );
  assert.equal((ics.match(/BEGIN:VEVENT/g) ?? []).length, 3);
  assert.match(
    ics,
    /UID:e1000000-0000-4000-8000-000000000001@ntucc-meetup-feed/,
  );
  assert.match(ics, /STATUS:CONFIRMED/);
  assert.match(ics, /STATUS:TENTATIVE/);
  assert.match(ics, /STATUS:CANCELLED/);
  assert.ok(ics.replace(/\r\n /g, "").includes("SUMMARY:（候補中）候補活動"));
  assert.match(ics, /SEQUENCE:3/);
  assert.match(ics, /SEQUENCE:2/);
  assert.ok(!/ATTENDEE|ORGANIZER/.test(ics));
});

test("calendar feed API: flag, auth, token, isolation, headers, no secrets in logs", async () => {
  let flag = true,
    tokenHash: string | null = null,
    quota = true;
  const calls: { path: string; body: any }[] = [];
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
    calls.push({ path: url.pathname, body: data });
    const send = (v: any, s = 200) => {
      res.statusCode = s;
      res.setHeader("Content-Type", "application/json");
      res.end(JSON.stringify(v));
    };
    const rpc = url.pathname.replace("/rest/v1/rpc/", "");
    if (rpc === "is_feature_enabled") return send(flag);
    if (url.pathname === "/auth/v1/user")
      return send({ id: U, email: "a@b.c" });
    if (url.pathname === "/rest/v1/profiles")
      return send({ id: U, role: "member", passcode_verified: true });
    if (url.pathname === "/rest/v1/user_api_tokens")
      return send(
        req.method === "PATCH"
          ? []
          : { id: U, user_id: U, scopes: ["events:read"] },
      );
    if (rpc === "set_calendar_feed_token") {
      tokenHash = data.p_hash;
      return send({ active: true });
    }
    if (rpc === "revoke_calendar_feed_token") {
      tokenHash = null;
      return send(true);
    }
    if (rpc === "resolve_calendar_feed_token")
      return send(data.p_hash === tokenHash ? U : null);
    if (rpc === "consume_quota") return send(quota);
    if (rpc === "calendar_feed_events")
      return send(
        data.p_user === U
          ? [
              row({}),
              row({
                state: "waitlisted",
                event_id: "e1000000-0000-4000-8000-000000000002",
                title: "B",
              }),
            ]
          : [],
      );
    return send({ message: "Unexpected " + req.url }, 500);
  });
  await new Promise<void>((r) => backend.listen(0, "127.0.0.1", r));
  const old = {
    u: process.env.SUPABASE_URL,
    k: process.env.SUPABASE_SERVICE_ROLE_KEY,
  };
  process.env.SUPABASE_URL = `http://127.0.0.1:${(backend.address() as any).port}`;
  process.env.SUPABASE_SERVICE_ROLE_KEY = "test-only";
  const logged: string[] = [];
  const origLog = { l: console.log, e: console.error, w: console.warn };
  console.log =
    console.error =
    console.warn =
      (...a: unknown[]) => {
        logged.push(a.join(" "));
      };
  const call = (suffix: string, method = "GET", auth?: string) => {
    clearFeatureCache();
    return handler(
      new Request("https://example.test/api/calendar-feed" + suffix, {
        method,
        headers: auth ? { Authorization: auth } : {},
      }),
      { ip: "1.2.3.4" },
    );
  };
  try {
    clearFeedLimiter();
    // flag off: every route 404 FEATURE_DISABLED, including the ICS GET
    flag = false;
    for (const [s, m] of [
      ["", "POST"],
      ["", "DELETE"],
      ["/" + "x".repeat(10) + ".ics", "GET"],
    ] as const) {
      const r = await call(s, m, "Bearer jwt");
      assert.equal(r.status, 404);
      assert.equal((await r.json()).code, "FEATURE_DISABLED");
    }
    flag = true;

    // unauthenticated create rejected; API tokens rejected
    assert.equal((await call("", "POST")).status, 401);
    let r = await call("", "POST", "Bearer ntucc_sk_abc");
    assert.equal(r.status, 403);
    assert.equal((await r.json()).code, "INTERACTIVE_LOGIN_REQUIRED");
    assert.equal(tokenHash, null);
    assert.equal((await call("", "GET", "Bearer jwt")).status, 405);

    // create: plaintext returned once, only hash stored
    r = await call("", "POST", "Bearer jwt");
    assert.equal(r.status, 200);
    const created = await r.json();
    const token = created.url.match(/(ntucc_cal_[a-f0-9]{64})\.ics$/)![1];
    assert.ok(
      created.webcal_url.startsWith("webcal://example.test/api/calendar-feed/"),
    );
    assert.equal(tokenHash, hashFeedToken(token));
    assert.ok(
      !calls.some((c) => JSON.stringify(c.body).includes(token)),
      "plaintext sent to DB",
    );

    // token required / wrong token: 404 with no hint
    for (const s of [
      "/.ics",
      "/nope.ics",
      "/ntucc_cal_" + "0".repeat(64) + ".ics",
      "/" + token,
      "/" + token + ".ics/extra",
    ]) {
      r = await call(s);
      assert.equal(r.status, 404, s);
      assert.equal(await r.text(), "Not found");
    }

    // valid feed
    r = await call(`/${token}.ics`);
    assert.equal(r.status, 200);
    assert.equal(r.headers.get("content-type"), "text/calendar; charset=utf-8");
    assert.equal(r.headers.get("cache-control"), "private, max-age=300");
    assert.equal(r.headers.get("x-robots-tag"), "noindex");
    const ics = await r.text();
    assert.equal((ics.match(/BEGIN:VEVENT/g) ?? []).length, 2);
    assert.ok(!ics.includes(token) && !ics.includes(U));
    assert.ok(![...r.headers.values()].some((v) => v.includes(token)));
    assert.equal(
      calls.filter((c) => c.path.endsWith("calendar_feed_events")).at(-1)!.body
        .p_user,
      U,
    );

    // quota exceeded
    quota = false;
    assert.equal((await call(`/${token}.ics`)).status, 429);
    quota = true;

    // rotation: old token stops working
    r = await call("", "POST", "Bearer jwt");
    const token2 = (await r.json()).url.match(
      /(ntucc_cal_[a-f0-9]{64})\.ics$/,
    )![1];
    assert.notEqual(token, token2);
    assert.equal((await call(`/${token}.ics`)).status, 404);
    assert.equal((await call(`/${token2}.ics`)).status, 200);

    // flag off then on again: URL 404s, then works again
    flag = false;
    assert.equal((await call(`/${token2}.ics`)).status, 404);
    flag = true;
    assert.equal((await call(`/${token2}.ics`)).status, 200);

    // revoke
    r = await call("", "DELETE", "Bearer jwt");
    assert.equal(r.status, 200);
    assert.equal((await call(`/${token2}.ics`)).status, 404);

    // per-client limiter
    clearFeedLimiter();
    let last = 0;
    for (let i = 0; i < 70; i++) last = (await call("/bad.ics")).status;
    assert.equal(last, 429);

    // never logged
    assert.ok(!logged.join("\n").includes("ntucc_cal_"), "token in logs");
  } finally {
    console.log = origLog.l;
    console.error = origLog.e;
    console.warn = origLog.w;
    backend.close();
    process.env.SUPABASE_URL = old.u;
    process.env.SUPABASE_SERVICE_ROLE_KEY = old.k;
  }
});

test("token format", () => {
  assert.match(newFeedToken(), /^ntucc_cal_[a-f0-9]{64}$/);
});
