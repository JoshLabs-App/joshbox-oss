import {
  json,
  MAX_OTP_ATTEMPTS,
  OTP_COOLDOWN_MS,
  OTP_TTL_MS,
  randomHex,
  SESSION_TOUCH_INTERVAL_MS,
  sha256Hex,
} from "./shared.js";
import { clientIp, isLocked, LIMITS, setLock, shortHash, takeHourDay } from "./rate-limit.js";
import { EMAIL_ACCENT, EMAIL_ON_ACCENT } from "./email-tokens.js";
import { confirmLink, createEmailLink, describeDevice, linkInfo, pollLink } from "./email-link.js";

function generateOtpCode() {
  const buf = new Uint32Array(1);
  crypto.getRandomValues(buf);
  return String(buf[0] % 1000000).padStart(6, "0");
}

function normalizeEmail(raw) {
  return String(raw || "").trim().toLowerCase();
}

function isValidEmail(email) {
  return email.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email);
}

async function sendOtpEmail(env, email, code, confirmUrl) {
  if (!env.RESEND_API_KEY) {
    if (env.DEV_MODE === "1") {
      console.log(`[DEV_MODE] OTP for ${email}: ${code} ${confirmUrl || ""}`);
      return { sent: true, devCode: code };
    }
    throw new Error("邮件服务尚未配置 RESEND_API_KEY");
  }

  const res = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${env.RESEND_API_KEY}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      from: env.FROM_EMAIL || "JoshBox <noreply@joshlabs.app>",
      to: [email],
      subject: confirmUrl ? "JoshBox 登录确认" : `JoshBox 登录验证码：${code}`,
      html: `
        <div style="font-family:-apple-system,BlinkMacSystemFont,sans-serif;max-width:460px;margin:0 auto;padding:24px;">
          <h2 style="margin:0 0 12px;">登录 JoshBox</h2>
          ${confirmUrl ? `<p style="color:dimgray;font-size:14px;line-height:1.6;">点下面的按钮，再点一下和你屏幕上一样的数字，原来的窗口会自动登进。</p>
          <p style="text-align:center;margin:20px 0;"><a href="${confirmUrl}" style="display:inline-block;background:${EMAIL_ACCENT};color:${EMAIL_ON_ACCENT};text-decoration:none;font-size:17px;font-weight:600;padding:14px 32px;border-radius:10px;">确认登录</a></p>
          <p style="color:dimgray;font-size:14px;">或者输入验证码：</p>` : ""}
          <p style="color:dimgray;font-size:14px;line-height:1.6;">
            您正在登录 JoshBox 多设备同步，请在 10 分钟内输入以下 6 位验证码：
          </p>
          <div style="font-size:32px;font-weight:700;letter-spacing:8px;padding:16px 20px;background:whitesmoke;border-radius:10px;text-align:center;margin:18px 0;">
            ${code}
          </div>
          <p style="color:gray;font-size:12px;">如果不是您本人操作，请忽略此邮件。</p>
        </div>
      `,
    }),
  });

  if (!res.ok) {
    const errText = await res.text();
    throw new Error(`发送验证码邮件失败 (${res.status}): ${errText}`);
  }
  return { sent: true };
}

export async function authenticate(request, env, ctx) {
  const auth = request.headers.get("Authorization") || "";
  if (!auth.startsWith("Bearer ")) return null;
  const token = auth.slice(7).trim();
  if (!token) return null;

  const tokenHash = await sha256Hex(token);
  const row = await env.DB.prepare(
    "SELECT token_hash, email, device_id, device_name, platform, created_at, last_seen_at FROM sessions WHERE token_hash = ?"
  )
    .bind(tokenHash)
    .first();

  if (!row) return null;

  const now = Date.now();
  // Quota Guardrail: only write last_seen_at once per hour asynchronously
  if (now - Number(row.last_seen_at || 0) > SESSION_TOUCH_INTERVAL_MS) {
    const updatePromise = env.DB.prepare("UPDATE sessions SET last_seen_at = ? WHERE token_hash = ?")
      .bind(now, tokenHash)
      .run()
      .catch(() => {});
    if (ctx && typeof ctx.waitUntil === "function") {
      ctx.waitUntil(updatePromise);
    } else {
      await updatePromise;
    }
    return { ...row, last_seen_at: now };
  }

  return row;
}

export async function handleAuthRequestCode(request, env) {
  const body = await request.json();
  const email = normalizeEmail(body.email);
  if (!isValidEmail(email)) {
    return json({ error: "请输入有效的邮箱地址" }, 400);
  }

  const now = Date.now();
  const tooOften = () => json({ error: "发送过于频繁，请稍后再试" }, 429);

  // 按来源限流（同一来源每小时 / 每天最多触发多少封）
  const ipKey = await shortHash(`ip:${clientIp(request)}`);
  if (await takeHourDay(env.DB, `send-ip:${ipKey}`, LIMITS.sendIpPerHour, LIMITS.sendIpPerDay, now)) {
    return tooOften();
  }

  const existing = await env.DB.prepare("SELECT created_at FROM otp_codes WHERE email = ?")
    .bind(email)
    .first();
  if (existing && now - existing.created_at < OTP_COOLDOWN_MS) {
    const waitSec = Math.ceil((OTP_COOLDOWN_MS - (now - existing.created_at)) / 1000);
    return json({ error: `发送过于频繁，请 ${waitSec} 秒后再试` }, 429);
  }

  // 按邮箱限总量（45 秒冷却之外的每小时 / 每天总数）
  const emailKey = await shortHash(`em:${email}`);
  if (await takeHourDay(env.DB, `send-em:${emailKey}`, LIMITS.sendEmailPerHour, LIMITS.sendEmailPerDay, now)) {
    return tooOften();
  }

  const code = generateOtpCode();
  const codeHash = await sha256Hex(`${email}:${code}`);
  // 重发不清零已试次数；只有「上一个码的次数已用满」或「上一个码已过期」时，新码才从 0 重数。
  // 锁期间能不能试，由验证入口的锁判断拦住，不靠次数，所以这里不用看锁。
  await env.DB.prepare(
    `INSERT INTO otp_codes (email, code_hash, expires_at, attempts, created_at)
     VALUES (?, ?, ?, 0, ?)
     ON CONFLICT(email) DO UPDATE SET
       code_hash = excluded.code_hash,
       expires_at = excluded.expires_at,
       attempts = CASE WHEN attempts >= ? OR expires_at < ? THEN 0 ELSE attempts END,
       created_at = excluded.created_at`
  )
    .bind(email, codeHash, now + OTP_TTL_MS, now, MAX_OTP_ATTEMPTS, now)
    .run();

  const link = await createEmailLink(env.DB, email, describeDevice(request, body), now);
  const confirmUrl = `${new URL(request.url).origin}/v1/auth/confirm#t=${link.linkToken}`;
  const sendResult = await sendOtpEmail(env, email, code, confirmUrl);
  return json({
    ok: true,
    expiresInSeconds: Math.floor(OTP_TTL_MS / 1000),
    pendingId: link.pendingId,
    pick: link.pick,
    ...(sendResult.devCode ? { devCode: sendResult.devCode, devLinkToken: link.linkToken } : {}),
  });
}

export async function handleAuthVerifyCode(request, env, readSyncState) {
  const body = await request.json();
  const email = normalizeEmail(body.email);
  const code = String(body.code || "").trim();
  const deviceId = String(body.deviceId || randomHex(12)).slice(0, 80);
  const deviceName = String(body.deviceName || "Mac").slice(0, 80);
  const platform = String(body.platform || "macOS").slice(0, 32);

  const now = Date.now();

  // 原窗口轮询：邮件里点了「确认登录」并点对数字后换会话（不带 code 时）
  if (!code && typeof body.pendingId === "string" && body.pendingId) {
    const polled = await pollLink(env.DB, body.pendingId, now);
    if (polled === "pending") return json({ error: "link_pending" }, 409);
    if (polled === "expired") return json({ error: "link_login_expired" }, 401);
    return issueSession(env, polled.email, deviceId, deviceName, platform, now, readSyncState);
  }

  if (!isValidEmail(email) || !/^\d{6}$/.test(code)) {
    return json({ error: "邮箱或 6 位验证码格式不正确" }, 400);
  }

  // 以下全部是「先占名额再比对」：名额判断是一条带条件的更新，并发请求也绕不过去
  const tooMany = () => json({ error: "尝试次数过多，请稍后再试，或直接点登录邮件里的「确认登录」按钮" }, 429);
  const ipKey = await shortHash(`ip:${clientIp(request)}`);
  if (await takeHourDay(env.DB, `verify-ip:${ipKey}`, LIMITS.verifyIpPerHour, LIMITS.verifyIpPerDay, now)) {
    return tooMany();
  }
  // 这个邮箱现在没有有效验证码：没有东西可猜，不占邮箱名额、不上锁（来源名额上面已照常计）。
  // 注意：这条返回和「有码但输错」的返回不同，能看出此邮箱最近是否发过码；这是改动前就有的行为，不泄露是否注册。
  const live = await env.DB.prepare("SELECT 1 AS ok FROM otp_codes WHERE email = ? AND expires_at >= ?")
    .bind(email, now)
    .first();
  if (!live) return json({ error: "验证码已过期，请重新获取" }, 400);
  const emailKey = await shortHash(`em:${email}`);
  if (await isLocked(env.DB, emailKey, now)) return tooMany();
  const capHit = await takeHourDay(
    env.DB, `verify-em:${emailKey}`, LIMITS.verifyEmailPerHour, LIMITS.verifyEmailPerDay, now
  );
  if (capHit) {
    await setLock(env.DB, emailKey, capHit === "hour" ? LIMITS.lockAfterHourCapMs : LIMITS.lockAfterDayCapMs, now);
    return tooMany();
  }

  // 本验证码名额：一条语句里「判断没超限 + 加一 + 返回」
  const otp = await env.DB.prepare(
    `UPDATE otp_codes SET attempts = attempts + 1
     WHERE email = ? AND expires_at >= ? AND attempts < ?
     RETURNING code_hash, attempts`
  )
    .bind(email, now, MAX_OTP_ATTEMPTS)
    .first();

  if (!otp) {
    const stale = await env.DB.prepare("SELECT attempts FROM otp_codes WHERE email = ? AND expires_at >= ?")
      .bind(email, now)
      .first();
    if (stale) {
      await setLock(env.DB, emailKey, LIMITS.lockAfterCodeExhaustedMs, now);
      return json({ error: "验证码尝试次数过多，请重新获取" }, 429);
    }
    // 上面查过有码后又过期 / 被并发用掉：同一句话
    return json({ error: "验证码已过期，请重新获取" }, 400);
  }

  const inputHash = await sha256Hex(`${email}:${code}`);
  // 输对后用「按码删除」换取唯一一次使用权，并发提交同一个对码也只会成功一次
  const consumed =
    inputHash === otp.code_hash
      ? await env.DB.prepare("DELETE FROM otp_codes WHERE email = ? AND code_hash = ?")
          .bind(email, otp.code_hash)
          .run()
      : null;
  if (!consumed || Number(consumed.meta?.changes ?? 0) < 1) {
    if (otp.attempts >= MAX_OTP_ATTEMPTS) {
      await setLock(env.DB, emailKey, LIMITS.lockAfterCodeExhaustedMs, now);
    }
    return json({ error: "验证码错误" }, 400);
  }
  return issueSession(env, email, deviceId, deviceName, platform, now, readSyncState);
}

async function issueSession(env, email, deviceId, deviceName, platform, now, readSyncState) {
  await env.DB.prepare("DELETE FROM sessions WHERE email = ? AND device_id = ?")
    .bind(email, deviceId)
    .run();

  const token = randomHex(32);
  const tokenHash = await sha256Hex(token);
  await env.DB.prepare(
    `INSERT INTO sessions (token_hash, email, device_id, device_name, platform, created_at, last_seen_at)
     VALUES (?, ?, ?, ?, ?, ?, ?)`
  )
    .bind(tokenHash, email, deviceId, deviceName, platform, now, now)
    .run();

  const syncState = await readSyncState(env, email);
  return json({
    ok: true,
    token,
    email,
    deviceId,
    deviceName,
    sync: syncState,
  });
}

export async function handleAuthMe(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const devicesRes = await env.DB.prepare(
    "SELECT device_id, device_name, platform, created_at, last_seen_at FROM sessions WHERE email = ? ORDER BY last_seen_at DESC"
  )
    .bind(session.email)
    .all();

  const devices = (devicesRes.results || []).map((d) => ({
    deviceId: d.device_id,
    deviceName: d.device_name,
    platform: d.platform,
    createdAt: d.created_at,
    lastSeenAt: d.last_seen_at,
    isCurrent: d.device_id === session.device_id,
  }));

  return json({
    ok: true,
    email: session.email,
    deviceId: session.device_id,
    devices,
  });
}

export async function handleAuthLogout(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录" }, 401);

  let targetDeviceId = session.device_id;
  try {
    const body = await request.json();
    if (body && body.deviceId) {
      targetDeviceId = String(body.deviceId);
    }
  } catch {}

  await env.DB.prepare("DELETE FROM sessions WHERE email = ? AND device_id = ?")
    .bind(session.email, targetDeviceId)
    .run();

  return json({ ok: true, removedDeviceId: targetDeviceId });
}

export async function handleAuthLinkInfo(request, env) {
  const body = await request.json().catch(() => ({}));
  return json(await linkInfo(env.DB, String(body.token || "")));
}

export async function handleAuthLinkConfirm(request, env) {
  const body = await request.json().catch(() => ({}));
  return json({ result: await confirmLink(env.DB, String(body.token || ""), Number(body.pick)) });
}
