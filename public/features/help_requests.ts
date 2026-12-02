import { registerFeature, type FeatureCtx } from "../feature-registry";
import { reportAttrs } from "./content_reports";
import "./help_requests.css";

type Req = {
  id: string;
  title: string;
  body: string;
  tags: string[];
  status: "open" | "resolved" | "closed";
  anonymous: boolean;
  requester_name: string | null;
  is_mine: boolean;
  response_count?: number;
  helpful_response_id: string | null;
  resolved_note?: string | null;
  created_at: string;
  hidden?: boolean;
  responses?: Resp[];
};
type Resp = {
  id: string;
  responder_id: string;
  responder_name: string;
  body: string;
  created_at: string;
  is_helpful: boolean;
  is_mine: boolean;
};

const STATUS_LABEL = { open: "求助中", resolved: "已解決", closed: "已關閉" };
const ERRORS: Record<string, string> = {
  FEATURE_DISABLED: "求助功能目前未開啟",
  MEMBER_REQUIRED: "請先完成登入與通關",
  REQUEST_NOT_FOUND: "找不到這則求助，可能已被關閉或隱藏",
  RESPONSE_NOT_FOUND: "找不到指定的回覆",
  CANNOT_RESPOND_OWN: "不能回覆自己的求助",
  BLOCKED: "無法回覆這則求助",
  NOT_OPEN: "這則求助已結束，無法再變更",
  RESPONSE_LIMIT: "這則求助的回覆已達上限（50 則）",
  RATE_LIMITED: "今日操作次數已達上限，請明天再試",
  INVALID_REQUEST: "標題（120 字內）與內容（2000 字內）皆為必填",
  INVALID_TAGS: "請選擇 1–5 個專長標籤，每個不超過 20 字",
  INVALID_RESPONSE: "回覆內容為必填（2000 字內）",
  INVALID_NOTE: "解決說明過長（上限 500 字）",
  INVALID_STATUS: "不支援的篩選條件",
  PII_DETECTED: "偵測到個資，請移除後再送出",
  VALIDATION_ERROR: "輸入格式不正確",
};
const friendly = (m: string) => ERRORS[m] ?? m ?? "操作失敗";
const fmt = (s: string) =>
  new Date(s).toLocaleString("zh-TW", { hour12: false });

async function rpc<T = any>(
  ctx: FeatureCtx,
  fn: string,
  args: Record<string, unknown> = {},
): Promise<T> {
  const { data, error } = await ctx.client!.rpc(fn, args);
  if (error) throw Error(friendly(error.message));
  return data as T;
}
async function api(
  ctx: FeatureCtx,
  path: string,
  method: string,
  payload: unknown,
) {
  const { data: s } = await ctx.client!.auth.getSession();
  if (!s.session) throw Error("請重新登入");
  const res = await fetch(`/api/v1/help-requests${path}`, {
    method,
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${s.session.access_token}`,
    },
    body: JSON.stringify(payload ?? {}),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    if (data.code === "PII_DETECTED")
      ctx.toast("後端偵測到個資，請重新檢視內容");
    throw Error(friendly(data.code));
  }
  return data;
}

function renderTags(ctx: FeatureCtx, tags: string[]) {
  return tags.map((t) => `<span class="hr-tag">${ctx.esc(t)}</span>`).join("");
}
const who = (ctx: FeatureCtx, r: Req) =>
  r.is_mine
    ? `我${r.anonymous ? "（匿名發問）" : ""}`
    : r.requester_name
      ? ctx.esc(r.requester_name)
      : "匿名同仁";

/** New-request / edit form with a tag picker (suggests member_directory_tags()). */
async function requestForm(
  box: HTMLElement,
  ctx: FeatureCtx,
  initial: Partial<Req>,
  done: (id?: string) => void,
) {
  const { esc } = ctx;
  const editing = !!initial.id;
  let suggestions: string[] = [];
  try {
    const rows = await rpc<{ tag: string }[]>(ctx, "member_directory_tags");
    suggestions = rows.map((r) => r.tag);
  } catch {
    /* directory feature may be off: free-text tags only */
  }
  const tags: string[] = [...(initial.tags ?? [])];
  box.innerHTML = `<form class="panel hr-form"><h2>${editing ? "編輯求助" : "發起求助"}</h2>
<label>標題（120 字內）<input name="title" required maxlength="120" value="${esc(initial.title ?? "")}"></label>
<label>想請教的內容（2000 字內，請勿輸入個資或病人資訊）<textarea name="body" required maxlength="2000" rows="6">${esc(initial.body ?? "")}</textarea></label>
<div class="hr-picker"><span class="sub">專長標籤（1–5 個，系統只會通知標籤相符、歡迎請教的同仁）</span>
<div class="hr-chosen" data-chosen></div>
<div class="row"><input data-taginput maxlength="20" placeholder="輸入標籤後按 Enter" list="hr-tag-suggest"><button type="button" class="secondary" data-addtag>加入</button></div>
<datalist id="hr-tag-suggest">${suggestions.map((t) => `<option value="${esc(t)}">`).join("")}</datalist>
<div class="hr-suggest" data-suggest></div></div>
${editing ? "" : `<label class="hr-anon"><input type="checkbox" name="anonymous"> 匿名發問（其他同仁看不到我的姓名）</label>`}
<p class="sub" data-err role="alert"></p>
<div class="actions"><button type="submit">${editing ? "儲存" : "送出求助"}</button><button type="button" class="ghost" data-cancel>取消</button></div></form>`;
  const form = box.querySelector("form")!;
  const chosen = box.querySelector<HTMLElement>("[data-chosen]")!;
  const input = box.querySelector<HTMLInputElement>("[data-taginput]")!;
  const sug = box.querySelector<HTMLElement>("[data-suggest]")!;
  const drawTags = () => {
    chosen.innerHTML = tags
      .map(
        (t, i) =>
          `<span class="hr-tag">${esc(t)}<button type="button" class="hr-x" data-rm="${i}" aria-label="移除 ${esc(t)}">×</button></span>`,
      )
      .join("");
    chosen.querySelectorAll<HTMLElement>("[data-rm]").forEach(
      (b) =>
        (b.onclick = () => {
          tags.splice(Number(b.dataset.rm), 1);
          drawTags();
        }),
    );
    sug.innerHTML = suggestions
      .filter((t) => !tags.some((x) => x.toLowerCase() === t.toLowerCase()))
      .slice(0, 12)
      .map(
        (t) =>
          `<button type="button" class="ghost hr-sugg" data-sug="${esc(t)}">+ ${esc(t)}</button>`,
      )
      .join("");
    sug
      .querySelectorAll<HTMLElement>("[data-sug]")
      .forEach((b) => (b.onclick = () => add(b.dataset.sug!)));
  };
  const add = (raw: string) => {
    const t = raw.trim().replace(/\s+/g, " ");
    if (!t) return;
    if (tags.some((x) => x.toLowerCase() === t.toLowerCase())) return;
    if (tags.length >= 5) return ctx.toast("最多 5 個標籤");
    tags.push(t.slice(0, 20));
    input.value = "";
    drawTags();
  };
  input.onkeydown = (e) => {
    if (e.key === "Enter") {
      e.preventDefault();
      add(input.value);
    }
  };
  box.querySelector<HTMLButtonElement>("[data-addtag]")!.onclick = () =>
    add(input.value);
  box.querySelector<HTMLButtonElement>("[data-cancel]")!.onclick = () => {
    box.innerHTML = "";
    done();
  };
  drawTags();
  form.onsubmit = (e) => {
    e.preventDefault();
    if (input.value.trim()) add(input.value);
    if (!tags.length) {
      box.querySelector("[data-err]")!.textContent = ERRORS.INVALID_TAGS;
      return;
    }
    void ctx.run(async () => {
      const f = new FormData(form);
      const reviewed = await ctx.review({
        title: f.get("title"),
        body: f.get("body"),
        tags,
      });
      if (!reviewed) return;
      const payload: Record<string, unknown> = {
        title: String(reviewed.payload.title),
        body: String(reviewed.payload.body),
        tags: reviewed.payload.tags,
        force_override: reviewed.force_override,
      };
      if (!editing) payload.anonymous = f.get("anonymous") === "on";
      const res = await api(
        ctx,
        editing ? `/${initial.id}` : "",
        editing ? "PUT" : "POST",
        payload,
      );
      ctx.toast(
        editing
          ? "已儲存"
          : `求助已送出${res.notified ? `，已通知 ${res.notified} 位相符的同仁` : ""}`,
      );
      box.innerHTML = "";
      done(res.id);
    });
  };
}

async function detailView(
  box: HTMLElement,
  ctx: FeatureCtx,
  id: string,
  back: () => void,
) {
  const { esc } = ctx;
  const r = await rpc<Req>(ctx, "get_help_request", { p_id: id });
  const responses = r.responses ?? [];
  const open = r.status === "open";
  box.innerHTML = `<div class="hr-detail"><button class="ghost" data-back>← 返回列表</button>
<article class="panel"${reportAttrs("help_request", r.id, r.is_mine ? ctx.user?.id : undefined)}>
<div class="row"><h2>${esc(r.title)}</h2><span class="hr-status hr-${r.status}">${STATUS_LABEL[r.status]}</span></div>
<div class="sub">${who(ctx, r)} · ${esc(fmt(r.created_at))}</div><div>${renderTags(ctx, r.tags)}</div>
<p class="hr-body">${esc(r.body)}</p>
${r.status === "resolved" && r.resolved_note ? `<p class="hr-note">解決說明：${esc(r.resolved_note)}</p>` : ""}
${r.is_mine && open ? `<div class="actions"><button class="secondary" data-edit>編輯</button><button class="ghost" data-close>關閉求助</button></div>` : ""}</article>
<section><h3>回覆（${responses.length}）</h3><div class="hr-responses">${
    responses
      .map(
        (x) =>
          `<article class="hr-response${x.is_helpful ? " hr-helpful" : ""}"${reportAttrs("help_response", x.id, x.is_mine ? ctx.user?.id : undefined)}>
<div class="sub"><strong>${esc(x.responder_name)}</strong> · ${esc(fmt(x.created_at))}${x.is_helpful ? ' · <span class="hr-badge">最有幫助</span>' : ""}</div>
<p class="hr-body">${esc(x.body)}</p>
<div class="actions">${r.is_mine && open ? `<label class="hr-pick"><input type="radio" name="helpful" value="${esc(x.id)}"> 標為最有幫助</label>` : ""}${!x.is_mine ? `<button class="ghost" data-msg="${esc(x.responder_id)}">私訊</button>` : ""}</div></article>`,
      )
      .join("") || '<p class="empty">還沒有回覆</p>'
  }</div></section>
${
  r.is_mine && open
    ? `<form class="panel hr-resolve"><h3>標記為已解決</h3><p class="sub">可在上方勾選最有幫助的回覆（選填）。</p>
<label>解決說明（選填，500 字內）<textarea name="note" maxlength="500" rows="2"></textarea></label><div class="actions"><button type="submit">標記已解決</button></div></form>`
    : !r.is_mine && open
      ? `<form class="panel hr-reply"><h3>我來回覆</h3><label>回覆內容（2000 字內，請勿輸入個資或病人資訊）<textarea name="body" required maxlength="2000" rows="4"></textarea></label><div class="actions"><button type="submit">送出回覆</button></div></form>`
      : ""
}</div>`;
  const q = <T extends HTMLElement>(s: string) => box.querySelector<T>(s);
  q("[data-back]")!.onclick = back;
  const reload = () => void ctx.run(() => detailView(box, ctx, id, back));
  const edit = q("[data-edit]");
  if (edit) edit.onclick = () => void requestForm(box, ctx, r, () => reload());
  const close = q("[data-close]");
  if (close)
    close.onclick = () =>
      void ctx.run(async () => {
        if (!confirm("確定要關閉這則求助嗎？關閉後其他人將看不到。")) return;
        await api(ctx, `/${id}/close`, "POST", {});
        ctx.toast("已關閉");
        back();
      });
  box
    .querySelectorAll<HTMLElement>("[data-msg]")
    .forEach((b) => (b.onclick = () => ctx.openMessage(b.dataset.msg!)));
  const reply = q<HTMLFormElement>(".hr-reply");
  if (reply)
    reply.onsubmit = (e) => {
      e.preventDefault();
      void ctx.run(async () => {
        const reviewed = await ctx.review({
          body: new FormData(reply).get("body"),
        });
        if (!reviewed) return;
        await api(ctx, `/${id}/responses`, "POST", {
          body: String(reviewed.payload.body),
          force_override: reviewed.force_override,
        });
        ctx.toast("已送出回覆，感謝您的協助");
        await detailView(box, ctx, id, back);
      });
    };
  const resolve = q<HTMLFormElement>(".hr-resolve");
  if (resolve)
    resolve.onsubmit = (e) => {
      e.preventDefault();
      void ctx.run(async () => {
        const note = String(new FormData(resolve).get("note") ?? "").trim();
        let text: string | null = null;
        let override = false;
        if (note) {
          const reviewed = await ctx.review({ note });
          if (!reviewed) return;
          text = String(reviewed.payload.note);
          override = reviewed.force_override;
        }
        const helpful =
          box.querySelector<HTMLInputElement>("[name=helpful]:checked")
            ?.value ?? null;
        await api(ctx, `/${id}/resolve`, "POST", {
          helpful_response_id: helpful,
          resolved_note: text,
          force_override: override,
        });
        ctx.toast("已標記為解決");
        await detailView(box, ctx, id, back);
      });
    };
}

async function renderPage(container: HTMLElement, ctx: FeatureCtx) {
  const { esc } = ctx;
  if (!ctx.client) {
    container.innerHTML =
      '<div class="panel"><h2>求助</h2><p class="sub">示範模式不提供求助，請連接 Supabase 後使用。</p></div>';
    return;
  }
  let status = "";
  let tag = "";
  let query = "";
  let offset = 0;
  const PAGE = 20;
  async function drawList() {
    container.innerHTML = `<div class="row"><h2>專長求助</h2><button id="hr-new">＋ 發起求助</button></div><div id="hr-form"></div>
<div class="hr-filters"><label>狀態<select id="hr-status">${[
      ["", "求助中與已解決"],
      ["open", "求助中"],
      ["resolved", "已解決"],
      ["mine", "我發起的"],
      ["closed", "我已關閉的"],
    ]
      .map(
        ([v, l]) =>
          `<option value="${v}" ${v === status ? "selected" : ""}>${l}</option>`,
      )
      .join(
        "",
      )}</select></label><label>標籤<input id="hr-tag" maxlength="20" value="${esc(tag)}" placeholder="例如 Python"></label><label>搜尋<input id="hr-q" value="${esc(query)}" placeholder="標題或內容"></label><button class="secondary" id="hr-go">搜尋</button></div>
<div id="hr-list" class="hr-list"><p class="sub">載入中…</p></div><div class="actions"><button class="ghost" id="hr-prev">上一頁</button><button class="ghost" id="hr-next">下一頁</button></div>`;
    const q = <T extends HTMLElement>(s: string) =>
      container.querySelector<T>(s)!;
    q("#hr-new").onclick = () =>
      void ctx.run(() =>
        requestForm(q("#hr-form"), ctx, {}, (id) => {
          if (id) void ctx.run(() => openDetail(id));
        }),
      );
    const apply = () => {
      status = q<HTMLSelectElement>("#hr-status").value;
      tag = q<HTMLInputElement>("#hr-tag").value.trim();
      query = q<HTMLInputElement>("#hr-q").value.trim();
      offset = 0;
      void ctx.run(drawList);
    };
    q("#hr-go").onclick = apply;
    q<HTMLSelectElement>("#hr-status").onchange = apply;
    q<HTMLInputElement>("#hr-q").onkeydown = (e) => {
      if (e.key === "Enter") apply();
    };
    q("#hr-prev").onclick = () => {
      offset = Math.max(0, offset - PAGE);
      void ctx.run(drawList);
    };
    q("#hr-next").onclick = () => {
      offset += PAGE;
      void ctx.run(drawList);
    };
    const rows = await rpc<Req[]>(ctx, "list_help_requests", {
      p_status: status || null,
      p_tag: tag || null,
      p_query: query || null,
      p_limit: PAGE,
      p_offset: offset,
    });
    q<HTMLButtonElement>("#hr-prev").disabled = offset === 0;
    q<HTMLButtonElement>("#hr-next").disabled = rows.length < PAGE;
    q("#hr-list").innerHTML = rows.length
      ? rows
          .map(
            (r) =>
              `<article class="hr-card" data-id="${esc(r.id)}" tabindex="0"><div class="row"><strong>${esc(r.title)}</strong><span class="hr-status hr-${r.status}">${STATUS_LABEL[r.status]}</span></div>
<div class="sub">${who(ctx, r)} · ${esc(fmt(r.created_at))} · ${r.response_count ?? 0} 則回覆${r.hidden ? " · 已被隱藏（僅您與管理員可見）" : ""}</div>
<div>${renderTags(ctx, r.tags)}</div><p class="hr-snippet">${esc(r.body.slice(0, 120))}${r.body.length > 120 ? "…" : ""}</p></article>`,
          )
          .join("")
      : '<p class="empty">目前沒有符合的求助</p>';
    container.querySelectorAll<HTMLElement>(".hr-card").forEach((card) => {
      const go = () => void ctx.run(() => openDetail(card.dataset.id!));
      card.onclick = go;
      card.onkeydown = (e) => {
        if (e.key === "Enter") go();
      };
    });
  }
  async function openDetail(id: string) {
    await detailView(container, ctx, id, () => void ctx.run(drawList));
  }
  await ctx.run(drawList);
}

registerFeature({
  key: "help_requests",
  nav: {
    id: "help_requests",
    label: "求助",
    iconPath:
      '<circle cx="12" cy="12" r="9"/><path d="M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.7.4-1 .9-1 1.7M12 17h.01"/>',
  },
  render: renderPage,
});
