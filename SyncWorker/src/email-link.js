// 邮件「确认登录」+ 确认页三选一配对数字，原窗口轮询自动登进（JoshLabs 标准，JOSHUA 2026-12-01）
// 样板：07CabinetX apps/api/src/email-link-login.ts（D-266）。库里只存 pendingId / linkToken 的 SHA-256，10 分钟有效。
import { sha256Hex } from "./shared.js";
import { PAGE_TOKENS_CSS } from "./email-tokens.js";

const TTL_MS = 10 * 60 * 1000;
const TOKEN = /^[A-Za-z0-9_-]{43}$/;
const TABLE = `CREATE TABLE IF NOT EXISTS email_link_logins (
  pending_hash TEXT PRIMARY KEY, link_hash TEXT NOT NULL UNIQUE, email TEXT NOT NULL,
  pick INTEGER NOT NULL, choices TEXT NOT NULL, device TEXT, status TEXT NOT NULL DEFAULT 'pending',
  expires_at INTEGER NOT NULL, created_at INTEGER NOT NULL)`;

function randomInt(max) {
  return crypto.getRandomValues(new Uint32Array(1))[0] % max;
}

export function randomToken() {
  const b = crypto.getRandomValues(new Uint8Array(32));
  return btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function pickNumbers() {
  const set = new Set();
  while (set.size < 3) set.add(10 + randomInt(90));
  const choices = [...set];
  return { pick: choices[randomInt(3)], choices };
}

export function describeDevice(req, body = {}) {
  const ua = req.headers.get("user-agent") || "";
  const named = String(body.deviceName || "").slice(0, 40);
  const os = String(body.platform || "") ||
    (/iPhone|iPad/.test(ua) ? "iOS" : /Android/.test(ua) ? "Android" : /Mac OS X|Darwin|CFNetwork/.test(ua) ? "Mac"
      : /Windows/.test(ua) ? "Windows" : /Linux/.test(ua) ? "Linux" : "");
  const city = req.cf?.city || "";
  return [named || os, city].filter(Boolean).join(" · ").slice(0, 80);
}

export async function createEmailLink(db, email, device, now = Date.now()) {
  const pendingId = randomToken();
  const linkToken = randomToken();
  const { pick, choices } = pickNumbers();
  await db.prepare(TABLE).run();
  await db.batch([
    db.prepare(`DELETE FROM email_link_logins WHERE expires_at < ?`).bind(now - TTL_MS),
    db.prepare(`UPDATE email_link_logins SET status = 'void' WHERE email = ? AND status = 'pending'`).bind(email),
    db.prepare(`INSERT INTO email_link_logins (pending_hash, link_hash, email, pick, choices, device, expires_at, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)`)
      .bind(await sha256Hex(pendingId), await sha256Hex(linkToken), email, pick, JSON.stringify(choices), device, now + TTL_MS, now),
  ]);
  return { pendingId, linkToken, pick };
}

async function rowByLink(db, token) {
  if (!TOKEN.test(String(token || ""))) return null;
  const hash = await sha256Hex(token);
  const row = await db.prepare(`SELECT email, pick, choices, device, status, expires_at, created_at FROM email_link_logins WHERE link_hash = ?`)
    .bind(hash).first().catch(() => null);
  return row ? { ...row, link_hash: hash } : null;
}

export async function linkInfo(db, token, now = Date.now()) {
  const row = await rowByLink(db, token);
  if (!row || row.status !== "pending" || row.expires_at < now) return { state: row?.status === "approved" ? "done" : "expired" };
  const email = row.email.replace(/^(.).*?(@.*)$/, "$1***$2");
  return { state: "pending", choices: JSON.parse(row.choices), device: row.device || "", createdAt: row.created_at, email };
}

export async function confirmLink(db, token, pick, now = Date.now()) {
  const row = await rowByLink(db, token);
  if (!row || row.status !== "pending" || row.expires_at < now) return "expired";
  const right = Number(pick) === Number(row.pick);
  const res = await db.prepare(`UPDATE email_link_logins SET status = ? WHERE link_hash = ? AND status = 'pending'`)
    .bind(right ? "approved" : "void", row.link_hash).run();
  if ((res.meta?.changes ?? 0) !== 1) return "expired";
  return right ? "ok" : "wrong";
}

export async function pollLink(db, pendingId, now = Date.now()) {
  if (!TOKEN.test(String(pendingId || ""))) return "expired";
  const hash = await sha256Hex(pendingId);
  const row = await db.prepare(`SELECT email, status, expires_at FROM email_link_logins WHERE pending_hash = ?`)
    .bind(hash).first().catch(() => null);
  if (!row || row.expires_at < now) return "expired";
  if (row.status === "pending") return "pending";
  if (row.status !== "approved") return "expired";
  const res = await db.prepare(`UPDATE email_link_logins SET status = 'used' WHERE pending_hash = ? AND status = 'approved'`).bind(hash).run();
  return (res.meta?.changes ?? 0) === 1 ? { email: row.email } : "expired";
}

export function renderConfirmPage() {
  const html = `<!doctype html>
<html lang="zh"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer"><meta name="robots" content="noindex"><title>JoshBox</title>
<style>
${PAGE_TOKENS_CSS}
body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 system-ui,-apple-system,sans-serif}
main{max-width:420px;margin:48px auto;padding:0 16px}
.card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:24px;text-align:center}
h1{font-size:20px;margin:0 0 8px}p{margin:0 0 16px;color:var(--muted)}
.nums{display:flex;gap:12px;justify-content:center;margin:20px 0}
.nums button{width:84px;height:84px;border-radius:16px;border:1px solid var(--line);background:var(--bg);color:var(--ink);font-size:34px;font-weight:700;cursor:pointer}
.nums button:active{border-color:var(--accent)}.meta{font-size:14px}.ok{color:var(--ok)}.err{color:var(--err)}
</style></head>
<body><main><div class="card" id="box"><p id="msg"></p></div></main>
<script>
const en=!/^zh/i.test(navigator.language||'');
const T=en?{load:'Loading…',title:'Sign in to JoshBox',pick:'Tap the number shown on the screen where you are signing in.',from:'Requested from ',ok:'Confirmed. Go back to the JoshBox window — it continues automatically.',wrong:'That number did not match, so this sign-in was cancelled. Start again from JoshBox.',gone:'This link has expired or was already used. Start again from JoshBox.',done:'Already confirmed.',fail:'Something went wrong. Please try again.'}
:{load:'正在打开…',title:'登录 JoshBox',pick:'点一下和你登录那个屏幕上一样的数字。',from:'发起登录：',ok:'已确认。回到 JoshBox 窗口，会自动登进。',wrong:'数字不对，这次登录已作废。请回到 JoshBox 重新发起。',gone:'这个链接已过期或已用过。请回到 JoshBox 重新发起。',done:'已经确认过了。',fail:'出了点问题，请再试一次。'};
const box=document.getElementById('box');document.getElementById('msg').textContent=T.load;
const token=(new URLSearchParams(location.hash.slice(1))).get('t')||'';history.replaceState(null,'',location.pathname);
async function post(p,b){const r=await fetch(p,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(b)});return r.json().catch(()=>({}))}
function say(t,c){box.replaceChildren();const p=document.createElement('p');p.textContent=t;if(c)p.className=c;box.append(p)}
async function choose(n){const j=await post('/v1/auth/link-confirm',{token,pick:n}).catch(()=>({}));
if(j.result==='ok')say(T.ok,'ok');else if(j.result==='wrong')say(T.wrong,'err');else if(j.result==='expired')say(T.gone,'err');else say(T.fail,'err')}
(async()=>{const j=await post('/v1/auth/link-info',{token}).catch(()=>({}));
if(j.state==='done')return say(T.done,'ok');if(j.state!=='pending')return say(T.gone,'err');
box.replaceChildren();const h=document.createElement('h1');h.textContent=T.title;const p=document.createElement('p');p.textContent=T.pick;
const nums=document.createElement('div');nums.className='nums';
for(const n of j.choices){const b=document.createElement('button');b.type='button';b.textContent=String(n);b.onclick=()=>{nums.querySelectorAll('button').forEach(x=>x.disabled=true);choose(n)};nums.append(b)}
const meta=document.createElement('p');meta.className='meta';meta.textContent=j.email+' · '+T.from+(j.device||'—')+' · '+new Date(j.createdAt).toLocaleTimeString();
box.append(h,p,nums,meta)})();
</script></body></html>`;
  return new Response(html, {
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "private, no-store",
      "referrer-policy": "no-referrer",
      "x-robots-tag": "noindex",
      "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; form-action 'none'; frame-ancestors 'none'; base-uri 'none'",
    },
  });
}
