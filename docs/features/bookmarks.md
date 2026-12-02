# F16 bookmarks — 收藏與「我的收藏」

Flag: `bookmarks` (inserted by migration 030, default off). Migration: `supabase/migrations/030_bookmarks.sql`. Tests: `tests/bookmarks.sql`.

## What
Verified members bookmark spaces (展示), published events, threads, pain points and accepted talks. Bookmarks are private; no counts are exposed or used for ranking.

## Permissions
- Table `bookmarks(user_id,target_type,target_id,created_at)`: RLS own-row SELECT only (flag on + verified); direct INSERT/UPDATE/DELETE are not granted.
- `toggle_bookmark(p_type,p_id) -> boolean` (true = added, false = removed). Adding requires the target to be visible to the caller under the same rules as `global_search` (025): `content_visible_to` for space/thread/pain_point, `is_published` events, accepted/scheduled talks while `talk_proposals` is on. Removing is always allowed. Cap 500 per user (`BOOKMARK_LIMIT`). Errors: `FEATURE_DISABLED`, `MEMBER_REQUIRED`, `INVALID_TARGET_TYPE`, `TARGET_NOT_FOUND`, `BOOKMARK_LIMIT`.
- `my_bookmarks(p_type default null,p_limit default 30,p_offset default 0)` returns `type,id,title,snippet,link,created_at,available`. Visibility is re-evaluated on every call; items no longer visible are returned with `available=false` and null title/snippet/link (nothing leaks) so the UI offers 移除.
- Turning the flag off hides the feature and keeps rows.

## UI
`public/features/bookmarks.ts`: nav 我的收藏 (type filter, pagination), `bookmarkButton(type,id,ctx)` and `bookmarkAttrs(type,id)` (splice into an opening tag; a MutationObserver injects the ☆/★ button, empty string while the flag is off). Hooked into: project cards and project header (app.ts), pain-point items (app.ts), thread opening (forum.ts), public event detail (public-events.ts). Talks (徵稿頁) are not hooked yet: add `${bookmarkAttrs("talk", t.id)}` to the accepted-talk card in `talk_proposals.ts`.

## Deploy
Apply migration 030, then enable `bookmarks` in the admin feature panel.
