import { createHash, randomBytes } from "node:crypto";
import { escape, fold, stamp } from "./event-calendar.js";

export type FeedRow = {
  event_id: string;
  title: string;
  location: string;
  starts_at: string;
  ends_at: string;
  updated_at: string;
  sequence: number;
  state: "registered" | "waitlisted" | "cancelled";
};

export const TOKEN_RE = /^ntucc_cal_[a-f0-9]{64}$/;
export const newFeedToken = () =>
  "ntucc_cal_" + randomBytes(32).toString("hex");
export const hashFeedToken = (t: string) =>
  createHash("sha256").update(t).digest("hex");

/** Title, time and location only, plus a link back to the site. No attendees, no descriptions. */
export function feedCalendar(rows: FeedRow[], origin: string) {
  const lines = [
    "BEGIN:VCALENDAR",
    "VERSION:2.0",
    "PRODID:-//NTUCC//Meetup Calendar Feed//ZH-TW",
    "CALSCALE:GREGORIAN",
    "METHOD:PUBLISH",
    "X-WR-CALNAME:NTUCC 我的活動",
    "REFRESH-INTERVAL;VALUE=DURATION:PT1H",
  ];
  for (const r of rows) {
    const cancelled = r.state === "cancelled";
    lines.push(
      "BEGIN:VEVENT",
      `UID:${r.event_id}@ntucc-meetup-feed`,
      // A cancelled entry must outrank the CONFIRMED one calendars already hold.
      `SEQUENCE:${(r.sequence ?? 0) + (cancelled ? 1 : 0)}`,
      `DTSTAMP:${stamp(r.updated_at)}`,
      `LAST-MODIFIED:${stamp(r.updated_at)}`,
      `DTSTART:${stamp(r.starts_at)}`,
      `DTEND:${stamp(r.ends_at)}`,
      `SUMMARY:${escape((r.state === "waitlisted" ? "（候補中）" : "") + r.title)}`,
      `LOCATION:${escape(r.location ?? "")}`,
      `DESCRIPTION:${escape("活動詳情：" + origin + "/")}`,
      `URL:${origin}/`,
      `STATUS:${cancelled ? "CANCELLED" : r.state === "waitlisted" ? "TENTATIVE" : "CONFIRMED"}`,
      "END:VEVENT",
    );
  }
  lines.push("END:VCALENDAR");
  return lines.map(fold).join("\r\n") + "\r\n";
}
