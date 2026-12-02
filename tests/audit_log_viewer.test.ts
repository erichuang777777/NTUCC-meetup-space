import test from "node:test";
import assert from "node:assert/strict";
import {
  detailText,
  exportCsv,
  rangeBounds,
  validateRange,
} from "../public/features/audit_log_viewer_lib.js";

test("range validation and Taipei bounds", () => {
  assert.equal(validateRange("2026-03-01", "2026-03-31"), "");
  assert.match(validateRange("2026-03-31", "2026-03-01"), /起日/);
  assert.match(validateRange("2025-01-01", "2026-03-01"), /1 年/);
  assert.deepEqual(rangeBounds("2026-03-01", "2026-03-02"), {
    p_from: "2026-03-01T00:00:00+08:00",
    p_to: "2026-03-02T23:59:59.999+08:00",
  });
});

test("CSV export has BOM and neutralises formula cells", () => {
  const csv = exportCsv([
    {
      source: "feature_flag",
      event_type: "flag_enabled",
      actor_name: "=cmd()",
      actor_id: "1",
      subject: "polls",
      occurred_at: "2026-03-10T04:00:00Z",
      detail: { enabled: true, matched_types: ["email", "phone"] },
    },
  ]);
  assert.ok(csv.startsWith("﻿"));
  assert.ok(csv.includes(`"'=cmd()"`));
  assert.ok(csv.includes("enabled=true matched_types=email|phone"));
  assert.equal(detailText(null), "");
});
