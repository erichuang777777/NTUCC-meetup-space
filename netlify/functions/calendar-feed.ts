import { authenticate, db, requireInteractive } from "./shared/auth-helper.js";
import { requireFeature } from "./shared/features.js";
import { checked, fail, HttpError, json } from "./shared/http.js";
import {
  feedCalendar,
  hashFeedToken,
  newFeedToken,
  TOKEN_RE,
  type FeedRow,
} from "./shared/calendar-feed.js";

// The feed URL is the only credential, so request abuse is limited twice:
// (1) an in-memory per-client limiter (best effort, per function instance). It exists because there is no user yet
//     when the token is wrong, so api_rate_limits (keyed by user_id) cannot be used for that case; and
// (2) the shared api_rate_limits table (consume_quota) per user once the token resolves.
const hits = new Map<string, { n: number; reset: number }>();
function ipLimited(ip: string, max = 60, windowMs = 600_000, now = Date.now()) {
  if (hits.size > 5000) hits.clear();
  const h = hits.get(ip);
  if (!h || h.reset <= now) {
    hits.set(ip, { n: 1, reset: now + windowMs });
    return false;
  }
  return ++h.n > max;
}
export const clearFeedLimiter = () => hits.clear();

const notFound = () =>
  new Response("Not found", {
    status: 404,
    headers: { "Content-Type": "text/plain", "Cache-Control": "no-store" },
  });

export default async function handler(req: Request, context?: { ip?: string }) {
  try {
    const rest = new URL(req.url).pathname
      .replace(/^.*\/calendar-feed\/?/, "")
      .split("/")
      .filter(Boolean);
    const client = db();
    await requireFeature(client, "calendar_feed");

    if (rest.length === 0) {
      if (req.method !== "POST" && req.method !== "DELETE")
        throw new HttpError(405, "METHOD_NOT_ALLOWED");
      const actor = (await authenticate(req))!;
      requireInteractive(actor);
      if (req.method === "DELETE") {
        checked(
          await client.rpc("revoke_calendar_feed_token", { p_user: actor.id }),
        );
        return json({ active: false });
      }
      const token = newFeedToken();
      checked(
        await client.rpc("set_calendar_feed_token", {
          p_user: actor.id,
          p_prefix: token.slice(0, 14),
          p_hash: hashFeedToken(token),
        }),
      );
      const url = `${new URL(req.url).origin}/api/calendar-feed/${token}.ics`;
      // The plaintext leaves only in this one response; it is never stored or logged.
      return json({
        active: true,
        url,
        webcal_url: url.replace(/^https?:/, "webcal:"),
      });
    }

    if (rest.length !== 1 || !rest[0].endsWith(".ics")) return notFound();
    if (req.method !== "GET" && req.method !== "HEAD")
      throw new HttpError(405, "METHOD_NOT_ALLOWED");
    const ip =
      context?.ip ??
      req.headers.get("x-nf-client-connection-ip") ??
      req.headers.get("x-forwarded-for")?.split(",")[0].trim() ??
      "unknown";
    if (ipLimited(ip))
      return new Response("Too many requests", {
        status: 429,
        headers: { "Retry-After": "600", "Cache-Control": "no-store" },
      });
    const token = rest[0].slice(0, -4);
    if (!TOKEN_RE.test(token)) return notFound();
    // Lookup is by SHA-256 hash through a unique index; the plaintext is never compared directly.
    const user = checked(
      await client.rpc("resolve_calendar_feed_token", {
        p_hash: hashFeedToken(token),
      }),
    );
    if (!user) return notFound();
    const ok = checked(
      await client.rpc("consume_quota", {
        p_user: user,
        p_action: "calendar_feed_get",
        p_limit: 120,
      }),
    );
    if (!ok)
      return new Response("Too many requests", {
        status: 429,
        headers: { "Retry-After": "3600", "Cache-Control": "no-store" },
      });
    const rows = (checked(
      await client.rpc("calendar_feed_events", { p_user: user }),
    ) ?? []) as FeedRow[];
    return new Response(
      req.method === "HEAD"
        ? null
        : feedCalendar(rows, new URL(req.url).origin),
      {
        status: 200,
        headers: {
          "Content-Type": "text/calendar; charset=utf-8",
          "Cache-Control": "private, max-age=300",
          "X-Robots-Tag": "noindex",
        },
      },
    );
  } catch (e) {
    return fail(e);
  }
}
