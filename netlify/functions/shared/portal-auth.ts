import { createHash, createPublicKey, verify } from "node:crypto";
import { db } from "./auth-helper.js";
import { HttpError } from "./http.js";

export type PortalActor = {
  sub: string;
  name: string;
  department: string;
  role: "user" | "device_manager" | "reviewer" | "admin" | "service";
  checked_at: number;
  version: number;
};

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const noncePattern = /^[0-9a-f]{32}$/;
const signaturePattern = /^[A-Za-z0-9_-]{86}$/;
const pathPattern = /^\/api\/v1\/portal\/[a-z0-9/-]{1,200}$/;

export function verifyPortalEnvelope(
  req: Request,
  rawBody: string,
  publicKeyPem: string,
  now = Date.now(),
): { actor: PortalActor; path: string; nonce: string } {
  const path = req.headers.get("x-portal-path") ?? "";
  const timestamp = req.headers.get("x-portal-timestamp") ?? "";
  const nonce = req.headers.get("x-portal-nonce") ?? "";
  const subject = req.headers.get("x-portal-subject") ?? "";
  const signature = req.headers.get("x-portal-signature") ?? "";
  if (
    !publicKeyPem ||
    !pathPattern.test(path) ||
    !/^\d{10}$/.test(timestamp) ||
    !noncePattern.test(nonce) ||
    subject.length > 1000 ||
    !/^[A-Za-z0-9_-]+$/.test(subject) ||
    !signaturePattern.test(signature) ||
    Math.abs(now - Number(timestamp) * 1000) > 30_000
  )
    throw new HttpError(401, "PORTAL_SIGNATURE_INVALID");
  const signed = [
    req.method,
    path,
    createHash("sha256").update(rawBody).digest("hex"),
    timestamp,
    nonce,
    subject,
  ].join("\n");
  let actor: PortalActor;
  try {
    if (
      !verify(
        null,
        Buffer.from(signed),
        createPublicKey(publicKeyPem),
        Buffer.from(signature, "base64url"),
      )
    )
      throw new Error("Signature mismatch");
    actor = JSON.parse(Buffer.from(subject, "base64url").toString("utf8"));
  } catch {
    throw new HttpError(401, "PORTAL_SIGNATURE_INVALID");
  }
  if (
    !actor ||
    !uuid.test(actor.sub) ||
    typeof actor.name !== "string" ||
    !actor.name.trim() ||
    actor.name.length > 100 ||
    typeof actor.department !== "string" ||
    actor.department.length > 100 ||
    !["user", "device_manager", "reviewer", "admin", "service"].includes(actor.role) ||
    !Number.isInteger(actor.checked_at) ||
    (actor.version !== undefined && (!Number.isSafeInteger(actor.version) || actor.version < 0)) ||
    actor.checked_at * 1000 > now + 30_000 ||
    now - actor.checked_at * 1000 >= 15 * 60_000
  )
    throw new HttpError(401, "PORTAL_IDENTITY_EXPIRED");
  actor.version ??= 0;
  return { actor, path, nonce };
}

export async function authenticatePortalRequest(req: Request, rawBody: string) {
  const envelope = verifyPortalEnvelope(
    req,
    rawBody,
    process.env.PORTAL_PUBLIC_KEY_PEM ?? "",
  );
  const { data, error } = await db().rpc("accept_portal_nonce", {
    p_nonce: envelope.nonce,
  });
  if (error) throw new HttpError(503, "PORTAL_REPLAY_CHECK_UNAVAILABLE");
  if (!data) throw new HttpError(401, "PORTAL_REPLAYED_REQUEST");
  return envelope;
}
