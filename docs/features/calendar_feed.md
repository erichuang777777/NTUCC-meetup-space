# F17 個人行事曆訂閱（`calendar_feed`）

每位已驗證同仁可建立一條私人 ICS 訂閱連結，把「自己已報名的活動」同步到 Google／Apple／Outlook 行事曆。連結本身就是憑證（等同密碼）。

## 權限與隱私

- 建立／重設／撤銷：僅限網頁互動登入（API 金鑰 `ntucc_sk_` 一律 403 `INTERACTIVE_LOGIN_REQUIRED`）。
- 每人最多一條有效金鑰；重設會立即讓舊連結失效。資料庫只存 SHA-256 雜湊與前 14 字元前綴，明文只在建立時回應一次。
- Feed 僅含自己的報名：標題、時間、地點與回到網站的連結；沒有說明、名單或他人資料。
- 已核准且狀態為 registered 的活動為 `CONFIRMED`；候補（waitlisted）為 `TENTATIVE` 並加「（候補中）」。取消的報名或活動，在活動開始後 30 天內以 `STATUS:CANCELLED` 輸出（SEQUENCE 加 1）。未發布活動不輸出。
- 關閉 flag 不刪資料：舊連結回 404 `FEATURE_DISABLED`，重新開啟後恢復可用。

## 資料庫（`031_calendar_feed.sql`）

| 物件                                                   | 說明                                                                                                        |
| ------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------- |
| `calendar_feed_tokens`                                 | `user_id` 主鍵、`token_prefix`、`token_hash` unique、`created_at`、`last_used_at`。僅 service_role 可存取。 |
| `my_calendar_feed_status()`                            | 已驗證成員讀自己的狀態（active、前綴、建立與最近使用時間）。                                                |
| `set_calendar_feed_token / revoke_calendar_feed_token` | 僅 service_role；建立／輪替與撤銷。                                                                         |
| `resolve_calendar_feed_token(hash)`                    | 僅 service_role；以雜湊查詢，未驗證成員回 null；`last_used_at` 每小時最多更新一次。                         |
| `calendar_feed_events(user)`                           | 僅 service_role；只回該使用者自己的列。                                                                     |

## API（Netlify function `calendar-feed`，`/api/*` 已自動導向，無需額外 redirect）

| 路由                                 | 說明                                                     |
| ------------------------------------ | -------------------------------------------------------- |
| `POST /api/calendar-feed`            | 建立／重設，回傳 `{ url, webcal_url }`（僅此一次）。     |
| `DELETE /api/calendar-feed`          | 撤銷。                                                   |
| `GET /api/calendar-feed/<token>.ics` | 以 token 為唯一憑證；無效／已撤銷一律 404 且無任何提示。 |

所有路由先 `requireFeature(db,'calendar_feed')`。ICS 回應：`text/calendar; charset=utf-8`、`Cache-Control: private, max-age=300`、`X-Robots-Tag: noindex`。限流：每 IP 10 分鐘 60 次（單一 function instance 的記憶體限流，因無使用者可記帳）加上每使用者每小時 120 次（`consume_quota`）。不記錄 token 或完整 URL。

## 部署

1. 執行 migration `031_calendar_feed.sql`（同時新增 `calendar_feed` flag，預設關閉）。
2. 部署 functions 與前端；管理後台開啟 `calendar_feed`。
