# F18 專長求助配對（`help_requests`）

同仁發「求助」並選專長標籤；系統在同一交易內通知同仁名錄中「公開 + 歡迎請教」且標籤相符的同仁。Flag：`help_requests`（預設關閉；關閉不刪資料）。Migration：`supabase/migrations/032_help_requests.sql`（需先完成 001–029；用到 014 `notify`、015 名錄、018 內容審核與 `report_text_has_pii`）。

## 資料

- `help_requests(id, requester_id, title≤120, body≤2000, tags text[] 1–5 個（每個≤20 字，與名錄同樣的正規化與不分大小寫去重）, status open|resolved|closed, anonymous, resolved_note≤500, helpful_response_id, created_at, updated_at, resolved_at)`
- `help_responses(id, request_id, responder_id, body≤2000, created_at)`：每則求助最多 50 則、每人每日（滾動 24 小時）最多 20 則；發問者不能回覆自己的求助；彼此封鎖者不能回覆。
- `help_request_notified(request_id, user_id)`：記錄已通知對象，保證同一人不會因同一求助被通知兩次。無任何 authenticated 權限。
- 每人每日最多發起 10 則求助。

## 權限與匿名

- `help_requests` 直接 select：僅發問者本人與管理員，且 **column grant 不含 `requester_id`**（匿名求助連管理員也查不到發問者）。其他人一律透過 RPC。
- `help_responses`、`help_request_notified` 無直接 select，只經 `get_help_request()`。
- `list_help_requests` / `get_help_request` 不回傳 `requester_id`；`requester_name` 在匿名時為 null（發問者自己除外）。回覆者姓名一律顯示（回覆不可匿名）。
- 可見性：任何已驗證同仁可讀 open/resolved；closed 僅發問者與管理員；被 F5 隱藏者僅發問者／管理員可見（回覆同理，回覆者本人亦可見自己被隱藏的回覆）。
- 管理員檢舉佇列預覽對匿名求助顯示「匿名同仁」且 `author_id` 為 null；管理員以請求 id 呼叫既有 `moderate_content('help_request'|'help_response', id, …)` 處置。

## 配對與通知

建立求助時（同一交易，需 `member_directory` 開啟）：從 `listed AND open_to_questions`、已通關、非發問者、非封鎖對（雙向）且標籤至少一個相符的名錄成員中，依相符標籤數遞減、再依「最近一次收到 `help_request_match` 通知最早者優先」，最多通知 20 人。

- `help_request_match`：標題「有人需要您的專長」，內文只有標籤（`標籤：a、b`），連結 `#help_requests`；payload 僅含 `request_id`，不含求助文字與發問者。
- `help_response`：每則新回覆通知發問者，標題「您的求助有新回覆」，內文僅回覆者顯示名稱。
- 經 `notify()`，自動遵守 F1 偏好與 `notifications` flag。

## 與 F5 內容審核的整合

036 擴充 `content_reports` / `content_moderation` 的 `target_type` 加入 `help_request`、`help_response`，並以 `create or replace` 重新定義 `content_chain`、`content_visible_to`、`content_preview`，同時就地改寫 `report_content` / `moderate_content` 的允許型別清單（原本寫死 5 種）。其他型別行為不變。UI 以既有 `reportAttrs` 加上「檢舉」按鈕。

## RPC

| RPC                                                                         | 授權          | 說明                                                                                                     |
| --------------------------------------------------------------------------- | ------------- | -------------------------------------------------------------------------------------------------------- |
| `create_help_request(p_actor,p_title,p_body,p_tags,p_anonymous,p_skip_pii)` | service_role  | 建立並配對通知，回傳求助與 `notified` 人數                                                               |
| `update_help_request(p_actor,p_id,p_title,p_body,p_tags,p_skip_pii)`        | service_role  | 僅發問者、僅 open；不重新通知                                                                            |
| `respond_to_help_request(p_actor,p_request,p_body,p_skip_pii)`              | service_role  | 僅 open；通知發問者                                                                                      |
| `resolve_help_request(p_actor,p_id,p_helpful,p_note,p_skip_pii)`            | service_role  | open → resolved，可指定一則最有幫助回覆                                                                  |
| `close_help_request(p_actor,p_id)`                                          | service_role  | open → closed                                                                                            |
| `list_help_requests(p_status,p_tag,p_query,p_limit,p_offset)`               | authenticated | `p_status`：空＝open+resolved；`open`/`resolved`；`closed`（自己的；管理員為全部）；`mine`（自己的全部） |
| `get_help_request(p_id)`                                                    | authenticated | 求助詳情與回覆（含 `responder_id`，可用於私訊）                                                          |

`p_skip_pii`：DB 端有 `report_text_has_pii` 檢查作為縱深防禦；它不理會 `force_override`，因此 service_role RPC 多一個 `p_skip_pii`，只有 API 在使用者經 PII 對話框確認並寫入 `pii_override_logs` 後才會傳 `true`。

錯誤碼：`FEATURE_DISABLED` `MEMBER_REQUIRED` `REQUEST_NOT_FOUND` `RESPONSE_NOT_FOUND` `CANNOT_RESPOND_OWN` `BLOCKED` `NOT_OPEN` `RESPONSE_LIMIT` `RATE_LIMITED` `INVALID_REQUEST` `INVALID_TAGS` `INVALID_RESPONSE` `INVALID_NOTE` `INVALID_STATUS` `PII_DETECTED`。

## HTTP API（`netlify/functions/help-requests-api.ts`）

需登入（互動式 session，不接受 API token）、`requireFeature`、後端 PII Guard（`422 PII_DETECTED`；`force_override: true` 寫入 `pii_override_logs`）。

- `POST /api/v1/help-requests`：`{title, body, tags[1..10], anonymous?, force_override?}`
- `PUT /api/v1/help-requests/:id`：同上（不含 anonymous）
- `POST /api/v1/help-requests/:id/responses`：`{body, force_override?}`
- `POST /api/v1/help-requests/:id/resolve`：`{helpful_response_id?, resolved_note?, force_override?}`
- `POST /api/v1/help-requests/:id/close`

## UI

導覽「求助」（`#help_requests`）：列表（狀態／標籤篩選與搜尋、分頁）、發起表單（標籤挑選器建議 `member_directory_tags()`、匿名開關、送出前 `ctx.review`）、詳情（回覆、私訊回覆者、發問者可標記最有幫助並解決／關閉／編輯）、檢舉按鈕。`NOTIFICATION_TYPES` 新增 `help_request_match`、`help_response`。

## 部署

1. 執行 `036_help_requests.sql`（在 029–033 之後）。2. 部署 Netlify。3. 管理後台開啟 `help_requests`（建議同時開啟 `notifications`、`member_directory`、`content_reports`）。
