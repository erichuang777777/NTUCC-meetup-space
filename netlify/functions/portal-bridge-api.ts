import { z } from "zod";
import { db } from "./shared/auth-helper.js";
import { fail, HttpError, json } from "./shared/http.js";
import { authenticatePortalRequest } from "./shared/portal-auth.js";
import { guard } from "./shared/pii-guard.js";

const uuid = z.string().uuid();
const eventInput = z.object({
  title: z.string().trim().min(1).max(200),
  description: z.string().max(10000),
  location: z.string().max(500),
  starts_at: z.iso.datetime({ offset: true }),
  ends_at: z.iso.datetime({ offset: true }),
  registration_opens_at: z.iso.datetime({ offset: true }),
  registration_closes_at: z.iso.datetime({ offset: true }),
  capacity: z.number().int().min(1).max(10000),
  is_published: z.boolean(),
  status: z.enum(["scheduled", "cancelled"]),
}).strict().refine((e) =>
  Date.parse(e.registration_opens_at) < Date.parse(e.registration_closes_at) &&
  Date.parse(e.registration_closes_at) <= Date.parse(e.starts_at) &&
  Date.parse(e.starts_at) < Date.parse(e.ends_at), "Invalid dates");
const topicInput = z.object({ title: z.string().trim().min(1).max(200), body: z.string().trim().min(1).max(10000) }).strict();
const replyInput = z.object({ body: z.string().trim().min(1).max(10000) }).strict();
const fields = "id,title,description,location,starts_at,ends_at,registration_opens_at,registration_closes_at,capacity,status,is_published";

function result<T>(response: { data: T; error: { message: string } | null }): T {
  if (response.error) {
    const code = ["EVENT_NOT_FOUND", "EVENT_STARTED", "EVENT_CANCELLED", "REGISTRATION_CLOSED", "EVENT_FULL", "CAPACITY_BELOW_REGISTRATIONS", "PORTAL_EVENT_BOUNDARY", "PORTAL_IDENTITY_REVOKED"].find((c) => response.error!.message.includes(c));
    throw new HttpError(code === "EVENT_NOT_FOUND" ? 404 : code === "PORTAL_IDENTITY_REVOKED" ? 403 : code ? 409 : 503, code ?? "MEETUP_DATA_UNAVAILABLE");
  }
  return response.data;
}
function parse<T extends z.ZodTypeAny>(schema: T, value: unknown): z.infer<T> {
  const parsed = schema.safeParse(value);
  if (!parsed.success) throw new HttpError(400, "INVALID_INPUT");
  return parsed.data;
}
export default async function handler(req: Request) {
  try {
    const raw = await req.text();
    if (raw.length > 20000) throw new HttpError(413, "PAYLOAD_TOO_LARGE");
    const { actor, path } = await authenticatePortalRequest(req, raw);
    const urlPath = new URL(req.url).pathname;
    if (urlPath !== path && urlPath !== "/.netlify/functions/portal-bridge-api" + path.slice("/api/v1/portal".length))
      throw new HttpError(401, "PORTAL_PATH_MISMATCH");
    let data: unknown;
    try { data = raw ? JSON.parse(raw) : {}; }
    catch { throw new HttpError(400, "INVALID_JSON"); }
    const parts = path.slice("/api/v1/portal/".length).split("/");
    const client = db();
    const method = req.method;
    if (actor.role === "service") {
      if (parts.join("/") !== "internal/cancel-user" || method !== "POST")
        throw new HttpError(403, "SERVICE_PATH_REQUIRED");
      const target = parse(z.object({ user_id: uuid, min_version: z.number().int().min(0).optional() }).strict(), data);
      return json({ cancelled: result(await client.rpc("cancel_portal_future_registrations_versioned", { p_user: target.user_id, p_min_version: target.min_version ?? 0 })) });
    }
    const admin = () => { if (actor.role !== "admin") throw new HttpError(403, "ADMIN_REQUIRED"); };
    const event = async (id: string) => {
      const row = result(await client.from("public_events").select(fields).eq("id", parse(uuid, id)).eq("audience", "portal").eq("is_published", true).maybeSingle());
      if (!row) throw new HttpError(404, "EVENT_NOT_FOUND");
      return row;
    };
    if (parts[0] === "events" && parts.length === 1 && method === "GET") {
      return json({ events: result(await client.from("public_events").select(fields).eq("audience", "portal").eq("is_published", true).order("starts_at", { ascending: false }).limit(500)) });
    }
    if (parts[0] === "events" && parts.length >= 2) {
      const id = parse(uuid, parts[1]);
      if (parts.length === 2 && method === "GET") {
        const row = await event(id);
        const registration = result(await client.from("event_registrations").select("id,status").eq("event_id", id).eq("portal_user_id", actor.sub).maybeSingle());
        return json({ event: row, registration });
      }
      if (parts.length === 3 && parts[2] === "registration") {
        if (method !== "POST" && method !== "DELETE") throw new HttpError(405, "METHOD_NOT_ALLOWED");
        return json(result(await client.rpc("register_portal_event_versioned", { p_user: actor.sub, p_event: id, p_name: actor.name, p_cancel: method === "DELETE", p_version: actor.version })));
      }
      if (parts.length === 3 && parts[2] === "topics") {
        await event(id);
        if (method === "GET") return json({ topics: result(await client.from("portal_event_topics").select("id,title,author_name,created_at").eq("event_id", id).order("created_at").order("id").limit(500)) });
        if (method === "POST") {
          const row = parse(topicInput, data);
          await guard(row, false, { id: actor.sub, role: actor.role, passcode_verified: true }, "rest_api");
          const response = await client.from("portal_event_topics").insert({ event_id: id, author_id: actor.sub, author_name: actor.name, ...row }).select("id").single();
          if (response.error?.message.includes("duplicate key")) throw new HttpError(409, "TOPIC_ALREADY_EXISTS");
          return json(result(response), 201);
        }
      }
    }
    if (parts[0] === "topics" && parts.length >= 2 && method === "GET") {
      const id = parse(uuid, parts[1]);
      const topic = result(await client.from("portal_event_topics").select("id,event_id,title,body,author_name,created_at").eq("id", id).maybeSingle());
      if (!topic) throw new HttpError(404, "TOPIC_NOT_FOUND");
      await event(topic.event_id);
      if (parts.length === 2) {
        const replies = result(await client.from("portal_event_replies").select("id,author_name,body,created_at").eq("topic_id", id).order("created_at").order("id").limit(500));
        return json({ topic, replies });
      }
    }
    if (parts[0] === "topics" && parts.length === 3 && parts[2] === "replies" && method === "POST") {
      const id = parse(uuid, parts[1]);
      const topic = result(await client.from("portal_event_topics").select("event_id").eq("id", id).maybeSingle());
      if (!topic) throw new HttpError(404, "TOPIC_NOT_FOUND");
      await event(topic.event_id);
      const row = parse(replyInput, data);
      await guard(row, false, { id: actor.sub, role: actor.role, passcode_verified: true }, "rest_api");
      return json(result(await client.from("portal_event_replies").insert({ topic_id: id, author_id: actor.sub, author_name: actor.name, ...row }).select("id").single()), 201);
    }
    if (parts[0] === "admin") {
      admin();
      if (parts[1] === "events" && parts.length === 2) {
        if (method === "GET") return json({ events: result(await client.from("public_events").select(fields).eq("audience", "portal").order("starts_at", { ascending: false }).limit(500)) });
        if (method === "POST") {
          const row = parse(eventInput, data);
          await guard({ title: row.title, description: row.description, location: row.location }, false, { id: actor.sub, role: actor.role, passcode_verified: true }, "rest_api");
          return json(result(await client.from("public_events").insert({ ...row, audience: "portal" }).select("id").single()), 201);
        }
      }
      if (parts[1] === "events" && parts.length === 3) {
        const id = parse(uuid, parts[2]);
        if (method === "PUT") {
          const row = parse(eventInput, data);
          await guard({ title: row.title, description: row.description, location: row.location }, false, { id: actor.sub, role: actor.role, passcode_verified: true }, "rest_api");
          const response = await client.from("public_events").update(row).eq("id", id).eq("audience", "portal").select("id").maybeSingle();
          const updated = result(response);
          if (!updated) throw new HttpError(404, "EVENT_NOT_FOUND");
          return json(updated);
        }
      }
      if (parts[1] === "events" && parts.length === 4 && parts[3] === "registrations" && method === "GET") {
        const id = parse(uuid, parts[2]);
        const exists = result(await client.from("public_events").select("id").eq("id", id).eq("audience", "portal").maybeSingle());
        if (!exists) throw new HttpError(404, "EVENT_NOT_FOUND");
        return json({ registrations: result(await client.from("event_registrations").select("id,portal_user_id,applicant_name,status,updated_at").eq("event_id", id).order("updated_at", { ascending: false }).limit(500)) });
      }
    }
    throw new HttpError(404, "NOT_FOUND");
  } catch (error) { return fail(error); }
}
