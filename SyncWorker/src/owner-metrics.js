// 主人端只读业务汇总接口（GET /api/owner/metrics?day=YYYY-MM-DD）：
// 校验 Authorization: Bearer <OWNER_METRICS_TOKEN>，不匹配返回 404；邮箱在源头打码。
import { json } from "./shared.js";

const TZ = "America/Toronto";

function torontoYesterday(nowMs = Date.now()) {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: TZ,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date(nowMs));
  const get = (t) => parts.find((p) => p.type === t)?.value || "";
  const dt = new Date(Date.UTC(Number(get("year")), Number(get("month")) - 1, Number(get("day")), 12, 0, 0));
  dt.setUTCDate(dt.getUTCDate() - 1);
  return dt.toISOString().slice(0, 10);
}

function torontoDayBoundsMs(dayStr) {
  const [y, m, d] = dayStr.split("-").map(Number);
  const findMidnight = (yy, mm, dd) => {
    for (const h of [4, 5, 3, 6]) {
      const ts = Date.UTC(yy, mm - 1, dd, h, 0, 0, 0);
      const parts = new Intl.DateTimeFormat("en-CA", {
        timeZone: TZ,
        year: "numeric",
        month: "2-digit",
        day: "2-digit",
        hour: "2-digit",
        hour12: false,
      }).formatToParts(new Date(ts));
      const v = (t) => Number(parts.find((p) => p.type === t)?.value ?? -1);
      const hr = v("hour") === 24 ? 0 : v("hour");
      if (v("year") === yy && v("month") === mm && v("day") === dd && hr === 0) return ts;
    }
    return Date.UTC(yy, mm - 1, dd, 5, 0, 0, 0);
  };
  const startMs = findMidnight(y, m, d);
  const next = new Date(Date.UTC(y, m - 1, d, 12, 0, 0));
  next.setUTCDate(next.getUTCDate() + 1);
  const endMs = findMidnight(next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate());
  return { startMs, endMs };
}

function maskEmail(raw) {
  const s = String(raw || "").trim();
  const at = s.indexOf("@");
  if (at <= 0) return "u***";
  return `${s.charAt(0)}***@${s.slice(at + 1)}`;
}

function safeEqual(a, b) {
  if (!a || !b || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export async function handleOwnerMetrics(request, env, url) {
  const expected = String(env.OWNER_METRICS_TOKEN || "").trim();
  const auth = request.headers.get("authorization") || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (!expected || !safeEqual(token, expected)) {
    return new Response("Not Found", { status: 404 });
  }

  const rawDay = url.searchParams.get("day") || "";
  const day = /^\d{4}-\d{2}-\d{2}$/.test(rawDay) ? rawDay : torontoYesterday();
  const { startMs, endMs } = torontoDayBoundsMs(day);

  const [signupRow, activeRow, clipRow, recentDevs] = await Promise.all([
    env.DB.prepare(`SELECT COUNT(DISTINCT email) AS n FROM sessions WHERE created_at >= ?1 AND created_at < ?2`)
      .bind(startMs, endMs)
      .first(),
    env.DB.prepare(
      `SELECT COUNT(DISTINCT em) AS n FROM (
         SELECT email AS em FROM sessions WHERE last_seen_at >= ?1 AND last_seen_at < ?2
         UNION
         SELECT email AS em FROM user_sync_state WHERE updated_at >= ?1 AND updated_at < ?2
         UNION
         SELECT email AS em FROM clipboard_items WHERE created_at >= ?1 AND created_at < ?2
       )`,
    )
      .bind(startMs, endMs)
      .all()
      .then((r) => r.results?.[0]),
    env.DB.prepare(`SELECT COUNT(*) AS n FROM clipboard_items WHERE created_at >= ?1 AND created_at < ?2`)
      .bind(startMs, endMs)
      .first(),
    env.DB.prepare(`SELECT email, platform, created_at FROM sessions ORDER BY created_at DESC LIMIT 8`).all(),
  ]);

  return json({
    app: "joshbox",
    day,
    generatedAt: Date.now(),
    metrics: {
      signups: { label: "新设备登录", value: Number(signupRow?.n || 0) },
      active: { label: "活跃账号", value: Number(activeRow?.n || 0) },
      core: { label: "云剪贴同步", value: Number(clipRow?.n || 0) },
      errors: { label: "报错", value: 0 },
    },
    pending: [],
    recent: (recentDevs.results || []).map((r) => ({
      kind: "device_login",
      at: Number(r.created_at || 0),
      title: `${r.platform || "Desktop"} 端连接`,
      detail: maskEmail(r.email),
    })),
  });
}
