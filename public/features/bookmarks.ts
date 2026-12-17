import { registerFeature, type FeatureCtx } from "../feature-registry";
import { isEnabled } from "../features";
import "./bookmarks.css";

export type BookmarkType = "space" | "event" | "thread" | "pain_point" | "talk";

const TYPES: { type: BookmarkType; label: string }[] = [
  { type: "space", label: "展示" },
  { type: "event", label: "活動" },
  { type: "thread", label: "討論" },
  { type: "pain_point", label: "痛點" },
  { type: "talk", label: "投稿" },
];
const label = (t: string) => TYPES.find((x) => x.type === t)?.label ?? t;
const PAGE_SIZE = 30;
const ERRORS: Record<string, string> = {
  TARGET_NOT_FOUND: "找不到這則內容，可能已被移除或轉為私人",
  BOOKMARK_LIMIT: "收藏已達上限（500 筆），請先移除不需要的項目",
  FEATURE_DISABLED: "收藏功能目前未開放",
  MEMBER_REQUIRED: "請先完成同仁驗證",
  INVALID_TARGET_TYPE: "此類內容無法收藏",
};
const friendly = (m: string) => ERRORS[m] ?? m ?? "操作失敗";
const escAttr = (v: unknown) =>
  String(v ?? "").replace(
    /[&<>"']/g,
    (c) =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[
        c
      ]!,
  );

/**
 * Attribute string to splice into a card/article opening tag. Empty while the
 * flag is off, so existing markup is unchanged. A ☆/★ button is injected into
 * the element by the observer below (like content_reports' reportAttrs).
 */
export function bookmarkAttrs(type: BookmarkType, id: unknown): string {
  if (!isEnabled("bookmarks") || !id) return "";
  return ` data-bookmark-type="${type}" data-bookmark-id="${escAttr(id)}"`;
}

function paint(btn: HTMLButtonElement, on: boolean) {
  btn.dataset.on = on ? "1" : "0";
  btn.textContent = on ? "★" : "☆";
  btn.setAttribute("aria-pressed", String(on));
  btn.title = on ? "取消收藏" : "收藏";
  btn.setAttribute("aria-label", on ? "取消收藏" : "加入收藏");
}

/** Toggle button. `initial` skips the per-button state lookup when the caller already knows it. */
export function bookmarkButton(
  type: BookmarkType,
  id: string,
  ctx: FeatureCtx,
  initial?: boolean,
): HTMLElement {
  const btn = document.createElement("button");
  btn.type = "button";
  btn.className = "ghost bookmark-btn";
  paint(btn, !!initial);
  btn.addEventListener("click", (ev) => {
    ev.stopPropagation();
    if (!ctx.client) return void ctx.toast("示範模式無法收藏");
    btn.disabled = true;
    void (async () => {
      try {
        const { data, error } = await ctx.client!.rpc("toggle_bookmark", {
          p_type: type,
          p_id: id,
        });
        if (error) throw new Error(friendly(error.message));
        paint(btn, data === true);
        ctx.toast(data === true ? "已加入收藏" : "已取消收藏");
      } catch (e) {
        ctx.toast(e instanceof Error ? e.message : "操作失敗");
      } finally {
        btn.disabled = false;
      }
    })();
  });
  if (initial === undefined && ctx.client)
    void (async () => {
      const { data } = await ctx
        .client!.from("bookmarks")
        .select("target_id")
        .eq("target_type", type)
        .eq("target_id", id);
      if (data?.length) paint(btn, true);
    })().catch(() => {});
  return btn;
}

// ---- inline buttons for any element carrying data-bookmark-* ----
let latestCtx: FeatureCtx | null = null;
let observer: MutationObserver | null = null;
let pending = false;
function decorate() {
  pending = false;
  const ctx = latestCtx;
  if (!ctx || !ctx.client || !isEnabled("bookmarks")) return;
  const byType = new Map<string, Map<string, HTMLButtonElement[]>>();
  document
    .querySelectorAll<HTMLElement>("[data-bookmark-type][data-bookmark-id]")
    .forEach((el) => {
      if (el.dataset.bookmarkDone) return;
      el.dataset.bookmarkDone = "1";
      const type = el.dataset.bookmarkType as BookmarkType;
      const id = el.dataset.bookmarkId!;
      const b = bookmarkButton(type, id, ctx, false) as HTMLButtonElement;
      el.append(b);
      if (!byType.has(type)) byType.set(type, new Map());
      const m = byType.get(type)!;
      m.set(id, [...(m.get(id) ?? []), b]);
    });
  for (const [type, m] of byType)
    void (async () => {
      const { data } = await ctx
        .client!.from("bookmarks")
        .select("target_id")
        .eq("target_type", type)
        .in("target_id", [...m.keys()]);
      for (const r of (data ?? []) as { target_id: string }[])
        for (const b of m.get(r.target_id) ?? []) paint(b, true);
    })().catch(() => {});
}
function start(ctx: FeatureCtx) {
  latestCtx = ctx;
  if (observer || typeof MutationObserver === "undefined") return;
  observer = new MutationObserver(() => {
    if (pending) return;
    pending = true;
    requestAnimationFrame(decorate);
  });
  observer.observe(document.body, { childList: true, subtree: true });
  decorate();
}

// ---- 我的收藏 page ----
type Item = {
  type: BookmarkType;
  id: string;
  title: string | null;
  snippet: string | null;
  link: string | null;
  created_at: string;
  available: boolean;
};

async function renderPage(container: HTMLElement, ctx: FeatureCtx) {
  const e = ctx.esc;
  if (!ctx.client) {
    container.innerHTML =
      '<section class="panel"><h2>我的收藏</h2><p class="muted">示範模式無法使用收藏。</p></section>';
    return;
  }
  let filter: string | null = null;
  let page = 0;
  async function draw() {
    let items: Item[] = [];
    try {
      const { data, error } = await ctx.client!.rpc("my_bookmarks", {
        p_type: filter,
        p_limit: PAGE_SIZE + 1,
        p_offset: page * PAGE_SIZE,
      });
      if (error) throw new Error(friendly(error.message));
      items = (data ?? []) as Item[];
    } catch (err) {
      container.innerHTML = `<section class="panel"><h2>我的收藏</h2><p class="muted">無法載入：${e(err instanceof Error ? err.message : "")}</p></section>`;
      return;
    }
    const more = items.length > PAGE_SIZE;
    items = items.slice(0, PAGE_SIZE);
    container.innerHTML = `<section class="panel bm-page"><h2>我的收藏</h2><p class="sub">收藏只有您自己看得到。內容若被隱藏、轉為私人或下架，會顯示為「已無法查看」，可自行移除。</p><div class="bm-chips">${[
      { type: null as string | null, label: "全部" },
      ...TYPES,
    ]
      .map(
        (t) =>
          `<button type="button" class="secondary bm-chip" data-f="${e(t.type ?? "")}" aria-pressed="${(t.type ?? null) === filter}">${e(t.label)}</button>`,
      )
      .join("")}</div><div class="bm-list">${
      items
        .map(
          (i) =>
            `<article class="bm-item${i.available ? "" : " bm-gone"}"><span class="badge">${e(label(i.type))}</span> ${
              i.available
                ? `<a href="${e(i.link)}"><b>${e(i.title)}</b></a>${i.snippet ? `<p class="muted">${e(i.snippet)}</p>` : ""}`
                : '<b class="muted">此內容已無法查看</b>'
            }<div class="row"><small class="muted">${e(new Date(i.created_at).toLocaleDateString("zh-TW"))} 收藏</small><button type="button" class="ghost" data-rm="${e(i.type)}:${e(i.id)}">移除</button></div></article>`,
        )
        .join("") || '<div class="empty">目前沒有收藏</div>'
    }</div><div class="actions"><button type="button" class="ghost" data-prev ${page === 0 ? "disabled" : ""}>上一頁</button><button type="button" class="ghost" data-next ${more ? "" : "disabled"}>下一頁</button></div></section>`;
    container.querySelectorAll<HTMLElement>(".bm-chip").forEach((b) => {
      b.onclick = () => {
        filter = b.dataset.f || null;
        page = 0;
        void draw();
      };
    });
    container.querySelector<HTMLElement>("[data-prev]")!.onclick = () => {
      page = Math.max(0, page - 1);
      void draw();
    };
    container.querySelector<HTMLElement>("[data-next]")!.onclick = () => {
      page++;
      void draw();
    };
    container.querySelectorAll<HTMLElement>("[data-rm]").forEach((b) => {
      b.onclick = () => {
        const [type, id] = b.dataset.rm!.split(":");
        void ctx.run(async () => {
          const { error } = await ctx.client!.rpc("toggle_bookmark", {
            p_type: type,
            p_id: id,
          });
          if (error) throw new Error(friendly(error.message));
          if (page > 0 && items.length === 1) page--;
          await draw();
        });
      };
    });
  }
  await draw();
}

registerFeature({
  key: "bookmarks",
  nav: {
    id: "bookmarks",
    label: "我的收藏",
    iconPath: '<path d="M6 3h12v18l-6-4-6 4Z"/>',
  },
  render: renderPage,
  topbar(ctx) {
    if (ctx.client && ctx.user && ctx.profile?.passcode_verified) start(ctx);
    return null;
  },
});
