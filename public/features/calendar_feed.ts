import { registerFeature, type FeatureCtx } from "../feature-registry";
import "./calendar_feed.css";

type Status = {
  active: boolean;
  token_prefix?: string;
  created_at?: string;
  last_used_at?: string | null;
};
type Issued = { url: string; webcal_url: string };

const ERRORS: Record<string, string> = {
  FEATURE_DISABLED: "行事曆訂閱功能目前未開啟",
  MEMBER_REQUIRED: "僅限已驗證同仁使用",
  INTERACTIVE_LOGIN_REQUIRED: "請使用網頁登入操作（不可使用 API 金鑰）",
  RATE_LIMITED: "操作過於頻繁，請稍後再試",
};
const fmt = (s?: string | null) =>
  s ? new Date(s).toLocaleString("zh-TW", { hour12: false }) : "尚未使用";

async function api(ctx: FeatureCtx, method: "POST" | "DELETE") {
  const { data } = await ctx.client!.auth.getSession();
  if (!data.session) throw Error("請重新登入");
  const res = await fetch("/api/calendar-feed", {
    method,
    headers: { Authorization: `Bearer ${data.session.access_token}` },
  });
  const out = await res.json().catch(() => ({}));
  if (!res.ok) throw Error(ERRORS[out.code] ?? "操作失敗");
  return out;
}

async function render(root: HTMLElement, ctx: FeatureCtx) {
  const { esc, client } = ctx;
  let status: Status = { active: false };
  let issued: Issued | null = null;
  if (!ctx.demo && client) {
    const { data, error } = await client.rpc("my_calendar_feed_status");
    if (error) throw Error(ERRORS[error.message] ?? error.message);
    status = data as Status;
  }
  const draw = () => {
    root.innerHTML = `<h2>行事曆訂閱</h2>
<p class="sub">把「我已報名的活動」同步到 Google、Apple 或 Outlook 行事曆。連結內只有活動名稱、時間與地點。</p>
<div class="cf-card">
 <p>狀態：<b>${status.active ? "已啟用" : "尚未建立"}</b>${
   status.active
     ? `<br><small>金鑰開頭 ${esc(status.token_prefix)}… · 建立於 ${esc(fmt(status.created_at))} · 最近使用 ${esc(fmt(status.last_used_at))}</small>`
     : ""
 }</p>
 <div class="cf-actions">
  <button type="button" id="cf-make">${status.active ? "重設連結" : "建立訂閱連結"}</button>
  ${status.active ? '<button type="button" id="cf-revoke" class="secondary">撤銷</button>' : ""}
 </div>
</div>
${
  issued
    ? `<div class="cf-card cf-secret" role="status">
 <p><b>請立即複製此連結，離開此頁後將無法再次顯示。</b>連結等同密碼，請勿分享。</p>
 <input id="cf-url" readonly value="${esc(issued.url)}" aria-label="訂閱連結" />
 <div class="cf-actions"><button type="button" id="cf-copy">複製連結</button>
 <a class="cf-link" href="${esc(issued.webcal_url)}">以 webcal:// 開啟（Apple／Outlook 桌面版）</a></div>
</div>`
    : ""
}
<div class="cf-card"><h3>如何加入</h3>
<ul>
<li><b>Google 日曆</b>：左側「其他日曆」＋ →「透過網址新增」→ 貼上連結。</li>
<li><b>Apple 行事曆</b>：檔案 →「新增行事曆訂閱…」→ 貼上連結（或點上方 webcal 連結）。</li>
<li><b>Outlook</b>：新增日曆 →「從網際網路訂閱」→ 貼上連結。</li>
</ul>
<small>各家日曆通常每數小時才重新整理一次，報名或取消後可能延遲。候補中的活動會標示「（候補中）」。</small></div>`;
    root.querySelector<HTMLButtonElement>("#cf-make")!.onclick = () => {
      const msg = status.active
        ? "重設後，舊的訂閱連結會立即失效，你需要在行事曆 App 重新貼上新連結。連結等同密碼，持有者可看到你報名的活動。確定重設？"
        : "將建立一條只屬於你的私人訂閱連結。連結等同密碼，持有者可看到你報名的活動名稱、時間與地點，請勿分享。確定建立？";
      if (!confirm(msg)) return;
      void ctx.run(async () => {
        if (ctx.demo || !client) {
          ctx.toast("預覽模式不會建立連結");
          return;
        }
        issued = (await api(ctx, "POST")) as Issued;
        status = {
          active: true,
          token_prefix: issued.url.split("/").pop()!.slice(0, 14),
          created_at: new Date().toISOString(),
          last_used_at: null,
        };
        draw();
      });
    };
    root
      .querySelector<HTMLButtonElement>("#cf-revoke")
      ?.addEventListener("click", () => {
        if (!confirm("撤銷後訂閱連結立即失效，行事曆將停止更新。確定撤銷？"))
          return;
        void ctx.run(async () => {
          await api(ctx, "DELETE");
          status = { active: false };
          issued = null;
          ctx.toast("已撤銷訂閱連結");
          draw();
        });
      });
    root
      .querySelector<HTMLButtonElement>("#cf-copy")
      ?.addEventListener("click", () => {
        const input = root.querySelector<HTMLInputElement>("#cf-url")!;
        void ctx.run(async () => {
          try {
            await navigator.clipboard.writeText(input.value);
          } catch {
            input.select();
            document.execCommand("copy");
          }
          ctx.toast("已複製連結");
        });
      });
  };
  draw();
}

registerFeature({
  key: "calendar_feed",
  nav: {
    id: "calendar_feed",
    label: "行事曆訂閱",
    iconPath:
      '<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M8 3v4M16 3v4M3 10h18"/>',
  },
  render,
});
