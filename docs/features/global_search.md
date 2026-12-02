# F12 全站搜尋 `global_search`

Migration: `supabase/migrations/025_global_search.sql`（需 001–023；於 schema `extensions` 啟用 `pg_trgm`）。

## 功能

頂部放大鏡開啟搜尋視窗：型別篩選、300ms 防抖、依型別分組、Enter 立即搜尋、Esc 關閉、點擊依 `link` 導向。

## RPC `global_search(p_query, p_types, p_limit, p_offset)`

- security definer，僅已驗證同仁；flag `global_search` 關閉 → `FEATURE_DISABLED`；非同仁 → `MEMBER_REQUIRED`；查詢長度 2–100（`QUERY_TOO_SHORT` / `QUERY_TOO_LONG`）；`%` `_` `\` 一律視為字面字元。
- 回傳 `type, id, title, snippet(≤160), link, created_at, score`；排序 = word_similarity + 標題/內文 ILIKE 加權 + 時間衰減。每個來源最多取最新 200 筆候選再排序；limit 上限 50。
- 型別：`announcement`（公布欄 + 已發布公開公告）、`event`（已發布；同仁可見 public/members）、`space`（僅 public、遵守 018 隱藏）、`thread` / `reply`（同 thread_read 規則 + 018 隱藏）、`pain_point`（018 隱藏）、`talk`（僅 accepted/scheduled，需 `talk_proposals` flag）、`member`（僅 listed、未封鎖，需 `member_directory` flag）。
- 可見性沿用 018 `content_visible_to`、015 `directory_blocked`；作者／管理員可見自己／所有被隱藏內容，與 RLS 一致。

## 部署

依序執行 025，於管理後台開啟 `global_search`。關閉 flag 不刪資料。無新增 Netlify function 或 redirect。

## M1 polish (migration 034)
- 錯字容錯：某來源 ILIKE 子字串無任何命中時，改用 `word_similarity(查詢, 文字) >= 0.4`（英文 6 字以上單字容許 1–2 個錯字；中文需約 5 字以上的詞組才有足夠 trigram，3 字詞無法模糊比對）。可見性條件於每個來源只定義一次，子字串與模糊路徑共用；模糊結果分數低於所有子字串結果（子字串 +2）；每來源仍最多 200 筆。
- 新增來源 `archive`：已發布的活動回顧（旗標 `event_archive` 關閉時不出現），標題為「活動標題「活動回顧」」，連結 `#event_archive`。
- `event_archive_space_options(p_event, p_query, p_limit)`：管理員專用，回傳公開且未隱藏的展示（本活動已排程講者的展示優先），供活動回顧管理介面的展示選擇器使用。
