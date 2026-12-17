import { z } from "zod";
import { db, authenticate, requireInteractive } from "./shared/auth-helper.js";
import { requireFeature } from "./shared/features.js";
import { body, fail, HttpError, json } from "./shared/http.js";
import { guard } from "./shared/pii-guard.js";

const uuid = z.string().uuid();
const requestSchema = z
  .object({
    title: z.string().trim().min(1).max(120),
    body: z.string().trim().min(1).max(2000),
    tags: z.array(z.string().trim().min(1).max(20)).min(1).max(10),
    anonymous: z.boolean().optional(),
    force_override: z.boolean().optional(),
  })
  .strict();
const responseSchema = z
  .object({
    body: z.string().trim().min(1).max(2000),
    force_override: z.boolean().optional(),
  })
  .strict();
const resolveSchema = z
  .object({
    helpful_response_id: uuid.nullable().optional(),
    resolved_note: z.string().trim().max(500).nullable().optional(),
    force_override: z.boolean().optional(),
  })
  .strict();
const emptySchema = z.object({}).strict();

const STATUS: Record<string, number> = {
  FEATURE_DISABLED: 404,
  REQUEST_NOT_FOUND: 404,
  RESPONSE_NOT_FOUND: 404,
  MEMBER_REQUIRED: 403,
  CANNOT_RESPOND_OWN: 403,
  BLOCKED: 403,
  NOT_OPEN: 409,
  RESPONSE_LIMIT: 409,
  RATE_LIMITED: 429,
  INVALID_REQUEST: 400,
  INVALID_TAGS: 400,
  INVALID_RESPONSE: 400,
  INVALID_NOTE: 400,
  PII_DETECTED: 422,
};
function rpcResult(r: { data: any; error: any }) {
  if (!r.error) return r.data;
  const code = Object.keys(STATUS).find((c) =>
    String(r.error.message ?? "").includes(c),
  );
  if (!code) throw new HttpError(400, "DATABASE_ERROR");
  throw new HttpError(STATUS[code], code);
}

export default async function handler(req: Request) {
  try {
    const path = new URL(req.url).pathname
      .replace(/^.*\/help-requests(?:-api)?\/?/, "")
      .split("/")
      .filter(Boolean);
    const [id, action] = path;
    if (
      path.length > 2 ||
      (action && !["responses", "resolve", "close"].includes(action))
    )
      throw new HttpError(404, "NOT_FOUND");
    if (id && !uuid.safeParse(id).success)
      throw new HttpError(400, "INVALID_ID");
    const client = db();
    await requireFeature(client, "help_requests");
    const actor = (await authenticate(req))!;
    requireInteractive(actor);

    if (action) {
      if (req.method !== "POST") throw new HttpError(405, "METHOD_NOT_ALLOWED");
      const raw = await body(req).catch((e) => {
        if (action === "close") return {};
        throw e;
      });
      if (action === "close") {
        emptySchema.parse(raw ?? {});
        return json(
          rpcResult(
            await client.rpc("close_help_request", {
              p_actor: actor.id,
              p_id: id,
            }),
          ),
        );
      }
      if (action === "responses") {
        const input = responseSchema.parse(raw);
        const override = input.force_override === true;
        await guard({ body: input.body }, override, actor, "web_ui");
        return json(
          rpcResult(
            await client.rpc("respond_to_help_request", {
              p_actor: actor.id,
              p_request: id,
              p_body: input.body,
              p_skip_pii: override,
            }),
          ),
          201,
        );
      }
      const input = resolveSchema.parse(raw);
      const override = input.force_override === true;
      if (input.resolved_note)
        await guard({ note: input.resolved_note }, override, actor, "web_ui");
      return json(
        rpcResult(
          await client.rpc("resolve_help_request", {
            p_actor: actor.id,
            p_id: id,
            p_helpful: input.helpful_response_id ?? null,
            p_note: input.resolved_note ?? null,
            p_skip_pii: override,
          }),
        ),
      );
    }
    if (id ? req.method !== "PUT" : req.method !== "POST")
      throw new HttpError(405, "METHOD_NOT_ALLOWED");
    const input = requestSchema.parse(await body(req));
    const override = input.force_override === true;
    // title/body/tags are free text shown to all verified members
    await guard(
      { title: input.title, body: input.body, tags: input.tags },
      override,
      actor,
      "web_ui",
    );
    if (id)
      return json(
        rpcResult(
          await client.rpc("update_help_request", {
            p_actor: actor.id,
            p_id: id,
            p_title: input.title,
            p_body: input.body,
            p_tags: input.tags,
            p_skip_pii: override,
          }),
        ),
      );
    return json(
      rpcResult(
        await client.rpc("create_help_request", {
          p_actor: actor.id,
          p_title: input.title,
          p_body: input.body,
          p_tags: input.tags,
          p_anonymous: input.anonymous === true,
          p_skip_pii: override,
        }),
      ),
      201,
    );
  } catch (e) {
    if (e instanceof z.ZodError) return json({ code: "VALIDATION_ERROR" }, 400);
    return fail(e);
  }
}
