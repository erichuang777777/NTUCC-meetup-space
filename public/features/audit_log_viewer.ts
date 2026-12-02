import { registerFeature, type FeatureCtx } from "../feature-registry";
import {
  SOURCES,
  defaultRange,
  detailText,
  exportCsv,
  rangeBounds,
  validateRange,
} from "./audit_log_viewer_lib";
import "./audit_log_viewer.css";

const ERRORS: Record<string, string> = {
  FEATURE_DISABLED: "稽核紀錄檢視目前未開啟",
  ADMIN_REQUIRED: "僅管理員可檢視",
  INVALID_RANGE: "日期範圍無效（最長 1 年）",
  INVALID_SOURCE: "不支援的來源",
  INVALID_LIMIT: "每頁筆數無效",
  INVALID_OFFSET: "頁碼無效",
  INVALID_QUERY: "請輸入 1–40 字的姓名關鍵字",
};
const friendly = (m: string) =>
  ERRORS[Object.keys(ERRORS).find((k) => m.includes(k)) ?? ""] ?? m;
const PAGE = 25;

async function renderAdmin(box: HTMLElement, ctx: FeatureCtx) {
  const e = ctx.esc;
  const range = defaultRange();
  let source = "",
    actor: { id: string; display_name: string } | null = null,
    offset = 0,
    error = "",
    actorHits: any[] = [];
  let list: any = null,
    summary: any = null;

  const rpc = async (fn: string, args: Record<string, unknown>) => {
    if (!ctx.client) throw new Error("示範模式不支援");
    const { data, error: err } = await ctx.client.rpc(fn, args);
    if (err) throw new Error(friendly(err.message));
    return data;
  };
  const bounds = () => rangeBounds(range.from, range.to);

  async function load(withSummary = true) {
    error = validateRange(range.from, range.to);
    if (error) return draw();
    try {
      list = await rpc("audit_log_list", {
        p_source: source || null,
        ...bounds(),
        p_actor: actor?.id ?? null,
        p_limit: PAGE,
        p_offset: offset,
      });
      if (withSummary) summary = await rpc("audit_log_summary", bounds());
    } catch (err) {
      list = null;
      error = err instanceof Error ? err.message : "載入失敗";
    }
    draw();
  }

  function draw() {
    const chip = (k: string, label: string) =>
      `<button type="button" class="ghost" data-src="${e(k)}" aria-pressed="${source === k}">${e(label)}</button>`;
    const counts = summary?.by_source ?? {};
    const rows: any[] = list?.rows ?? [];
    const total = list?.total ?? 0;
    const table = list
      ? `<div class="audit-table"><table><caption class="sr-only">稽核紀錄</caption><thead><tr><th>時間</th><th>來源</th><th>事件</th><th>操作者</th><th>對象</th><th>細節</th></tr></thead><tbody>${
          rows
            .map(
              (r) =>
                `<tr><td>${e(new Date(r.occurred_at).toLocaleString("zh-TW", { timeZone: "Asia/Taipei", hour12: false }))}</td><td>${e(SOURCES[r.source] ?? r.source)}</td><td>${e(r.event_type)}</td><td>${e(r.actor_name ?? "—")}</td><td>${e(r.subject ?? "—")}</td><td>${e(detailText(r.detail))}</td></tr>`,
            )
            .join("") ||
          `<tr><td colspan="6" class="empty">無符合的紀錄</td></tr>`
        }</tbody></table></div>
<div class="audit-bar"><span>共 ${total} 筆</span><button type="button" class="ghost" id="audit-prev"${offset <= 0 ? " disabled" : ""}>上一頁</button><button type="button" class="ghost" id="audit-next"${offset + PAGE >= total ? " disabled" : ""}>下一頁</button></div>`
      : "";
    const chips = Object.entries(SOURCES)
      .map(([k, v]) =>
        chip(k, `${v}${counts[k] != null ? `（${counts[k]}）` : ""}`),
      )
      .join("");
    box.innerHTML = `<h3>稽核紀錄</h3>
<p class="hint">為保護隱私，本頁刻意不顯示任何內容本文（訊息、檢舉說明、備註、Email、權杖等），僅顯示事件類型、操作者、對象代碼與時間。檢視與匯出本身也會被記錄，其他管理員可查閱。</p>
<div class="audit-chips" role="group" aria-label="來源">${chip("", "全部")}${chips}</div>
<form class="audit-bar" id="audit-form"><label>起日<input type="date" name="from" value="${e(range.from)}" required></label>
<label>迄日<input type="date" name="to" value="${e(range.to)}" required></label>
<label>操作者（姓名）<input type="search" name="actor" maxlength="40" value="${e(actor?.display_name ?? "")}" autocomplete="off"></label>
<button type="submit">套用</button>
<button type="button" class="ghost" id="audit-clear-actor"${actor ? "" : " hidden"}>清除操作者</button>
<button type="button" class="ghost" id="audit-export">匯出 CSV</button></form>
${actorHits.length ? `<ul class="audit-actors">${actorHits.map((a) => `<li><button type="button" class="ghost" data-actor="${e(a.id)}" data-name="${e(a.display_name)}">${e(a.display_name)}</button></li>`).join("")}</ul>` : ""}
${error ? `<p class="empty" role="alert">${e(error)}</p>` : ""}
${table}`;
    bind();
  }

  function bind() {
    box.querySelectorAll<HTMLButtonElement>("[data-src]").forEach((b) => {
      b.onclick = () => {
        source = b.dataset.src!;
        offset = 0;
        void load(false);
      };
    });
    const form = box.querySelector<HTMLFormElement>("#audit-form")!;
    form.onsubmit = async (ev) => {
      ev.preventDefault();
      const f = new FormData(form);
      range.from = String(f.get("from"));
      range.to = String(f.get("to"));
      const q = String(f.get("actor") ?? "").trim();
      offset = 0;
      actorHits = [];
      if (!q) actor = null;
      else if (q !== actor?.display_name) {
        try {
          actorHits = await rpc("audit_log_actors", { p_query: q });
          actor = null;
          if (!actorHits.length) error = "找不到符合的操作者";
        } catch (err) {
          error = err instanceof Error ? err.message : "查詢失敗";
        }
        if (actorHits.length) return draw();
      }
      void load();
    };
    box.querySelectorAll<HTMLButtonElement>("[data-actor]").forEach((b) => {
      b.onclick = () => {
        actor = { id: b.dataset.actor!, display_name: b.dataset.name! };
        actorHits = [];
        offset = 0;
        void load();
      };
    });
    const clr = box.querySelector<HTMLButtonElement>("#audit-clear-actor");
    if (clr)
      clr.onclick = () => {
        actor = null;
        actorHits = [];
        offset = 0;
        void load(false);
      };
    const go = (d: number) => () => {
      offset = Math.max(0, offset + d * PAGE);
      void load(false);
    };
    const prev = box.querySelector<HTMLButtonElement>("#audit-prev");
    const next = box.querySelector<HTMLButtonElement>("#audit-next");
    if (prev) prev.onclick = go(-1);
    if (next) next.onclick = go(1);
    box.querySelector<HTMLButtonElement>("#audit-export")!.onclick = () =>
      void ctx.run(async () => {
        const bad = validateRange(range.from, range.to);
        if (bad) throw new Error(bad);
        const r = await rpc("audit_log_export", {
          p_source: source || null,
          ...bounds(),
        });
        const url = URL.createObjectURL(
          new Blob([exportCsv(r.rows)], { type: "text/csv;charset=utf-8" }),
        );
        const a = document.createElement("a");
        a.href = url;
        a.download = `audit-log-${range.from}_${range.to}.csv`;
        a.click();
        setTimeout(() => URL.revokeObjectURL(url), 1000);
        ctx.toast(
          r.truncated
            ? `已匯出前 ${r.cap} 筆（結果超過上限，請縮小範圍）`
            : `已匯出 ${r.count} 筆`,
        );
      });
  }
  draw();
  await load();
}

registerFeature({
  key: "audit_log_viewer",
  adminPanel: { id: "admin-audit-log", label: "稽核紀錄", render: renderAdmin },
});
