// Pure helpers for the audit log viewer (no DOM, unit-testable).
import { toCsv, type Cell } from "./admin_dashboard_lib";

export const SOURCES: Record<string, string> = {
  pii_override: "PII 放行",
  member_admin: "成員管理",
  feature_flag: "功能開關",
  moderation: "版務處置",
  event_photo: "照片稽核",
  audit_access: "稽核檢視紀錄",
};

/** Date inputs (Taipei calendar days) to the timestamptz bounds the RPCs take. */
export function rangeBounds(from: string, to: string) {
  return { p_from: `${from}T00:00:00+08:00`, p_to: `${to}T23:59:59.999+08:00` };
}
/** Returns an error message, or "" when the range is acceptable (the DB allows at most 1 year). */
export function validateRange(from: string, to: string) {
  const a = Date.parse(`${from}T00:00:00+08:00`),
    b = Date.parse(`${to}T00:00:00+08:00`);
  if (Number.isNaN(a) || Number.isNaN(b)) return "請選擇日期";
  if (a > b) return "起日須早於迄日";
  if ((b - a) / 86400000 > 364) return "範圍最長 1 年";
  return "";
}
export function defaultRange(today = new Date(), days = 30) {
  const iso = (d: Date) =>
    new Intl.DateTimeFormat("sv-SE", { timeZone: "Asia/Taipei" }).format(d);
  return {
    from: iso(new Date(today.getTime() - days * 86400000)),
    to: iso(today),
  };
}
export const detailText = (d: Record<string, unknown> | null | undefined) =>
  Object.entries(d ?? {})
    .map(
      ([k, v]) =>
        `${k}=${Array.isArray(v) ? v.join("|") : v === null ? "" : String(v)}`,
    )
    .join(" ");

export function exportCsv(rows: any[]) {
  const head: Cell[] = [
    "來源",
    "事件",
    "操作者",
    "操作者 ID",
    "對象",
    "時間",
    "細節",
  ];
  return toCsv([
    head,
    ...rows.map((r) => [
      SOURCES[r.source] ?? r.source,
      r.event_type,
      r.actor_name,
      r.actor_id,
      r.subject,
      r.occurred_at,
      detailText(r.detail),
    ]),
  ]);
}
