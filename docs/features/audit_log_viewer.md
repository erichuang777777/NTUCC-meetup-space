# F19 稽核紀錄檢視 `audit_log_viewer`

管理員唯讀檢視並匯出既有稽核紀錄（管理後台「稽核紀錄」）。刻意不顯示內容本文。

## 來源與可顯示欄位（白名單）

| source         | 資料表                | 顯示                                        | 不顯示                          |
| -------------- | --------------------- | ------------------------------------------- | ------------------------------- |
| `pii_override` | `pii_override_logs`   | 操作者、通道、`matched_types`（僅類型名稱） | 比對到的字串                    |
| `member_admin` | `member_admin_events` | 事件、操作者、對象成員 ID                   | `details`（可能含 Email）、邀請 |
| `feature_flag` | `feature_flag_events` | flag key、開／關、操作者                    | —                               |
| `moderation`   | `moderation_events`   | 動作、對象類型與 ID、操作者                 | `note`、檢舉內容                |
| `event_photo`  | `event_photo_audit`   | 動作（限小寫英數底線）、照片 ID、操作者     | `reason`                        |
| `audit_access` | `audit_log_access`    | 誰在何時檢視／摘要／匯出                    | —                               |

`email_outbox` 與其他內容表不納入。

## 權限與 RPC

皆為 security definer，只授權 `authenticated`。檢查順序：`audit_log_viewer` flag（`FEATURE_DISABLED`）→ `is_admin()`（`ADMIN_REQUIRED`）→ 來源白名單（`INVALID_SOURCE`）→ 範圍 ≤ 1 年（`INVALID_RANGE`；未給時預設近 30 天）→ limit 1–200（`INVALID_LIMIT`）、offset ≥ 0。

- `audit_log_list(p_source, p_from, p_to, p_actor, p_limit=50, p_offset=0)` → `{total, rows[{source,event_type,actor_id,actor_name,subject,occurred_at,detail}]}`，新到舊。
- `audit_log_summary(p_from, p_to)` → `{by_source, by_day}`（Asia/Taipei 日，無姓名）。
- `audit_log_export(p_source, p_from, p_to)` → `{rows, count, truncated, cap=5000}`。
- `audit_log_actors(p_query)` → 最多 10 筆 `{id, display_name}`。

## 檢視也被稽核

`audit_log_access(id, admin_id, action list|summary|export, source, created_at)` 由 RPC 寫入（驗證失敗不寫），並作為 `audit_access` 來源供管理員互相查閱。append-only：所有角色（含 service_role）皆無權限，並有 trigger 阻擋 update/delete/truncate。

## 其他

- UI：來源 chips（含筆數）、日期範圍、姓名搜尋操作者、分頁表格、CSV 匯出（UTF-8 BOM，`= + - @` 開頭加 `'`）。
- 關閉 flag 不刪資料。部署：執行 033 migration，於管理後台開啟 `audit_log_viewer`。
