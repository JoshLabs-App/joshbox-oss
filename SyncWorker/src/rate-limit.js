// 登录防爆破 / 发码限流：计数全部落在已有的 otp_codes 表（不加表、不加字段、不用新绑定）。
// 计数行的 email 列用不含「@」的专用键（rl:...），合法邮箱必含「@」，所以不会和真验证码行撞键；
// expires_at 填窗口结束时刻，每日 04:00 的清理任务（DELETE ... WHERE expires_at < now）会顺带清掉。
import { sha256Hex } from "./shared.js";

export const HOUR_MS = 60 * 60 * 1000;
export const DAY_MS = 24 * HOUR_MS;

// 具体数字与理由见 SyncWorker/README.md「登录防爆破」
export const LIMITS = {
  verifyEmailPerHour: 10, // 同一邮箱每小时最多试 10 次验证码（含输对的那次）
  verifyEmailPerDay: 30, // 同一邮箱每天最多试 30 次
  verifyIpPerHour: 60, // 同一来源每小时最多试 60 次（给共用出口的办公室留余量）
  verifyIpPerDay: 200,
  sendEmailPerHour: 6, // 同一邮箱每小时最多发 6 封（45 秒冷却之外的总量）
  sendEmailPerDay: 20,
  sendIpPerHour: 20, // 同一来源每小时最多触发 20 封
  sendIpPerDay: 60,
  lockAfterCodeExhaustedMs: 15 * 60 * 1000, // 一个验证码 5 次用完 → 锁 15 分钟
  lockAfterHourCapMs: HOUR_MS, // 触发每小时上限 → 锁 1 小时
  lockAfterDayCapMs: 6 * HOUR_MS, // 触发每天上限 → 锁 6 小时（当天剩余尝试已被每天上限拦住，缩短后被人恶意锁住时恢复更快）
};

export async function shortHash(text) {
  return (await sha256Hex(text)).slice(0, 24);
}

export function clientIp(request) {
  // Cloudflare 边缘会覆盖这个头，调用方伪造不了；没有这个头（本机调试）统一归到 "unknown" 一个桶
  const raw = (request.headers.get("CF-Connecting-IP") || "").trim().toLowerCase();
  if (!raw) return "unknown";
  if (!raw.includes(":")) return raw; // IPv4 原样
  const dotted = raw.match(/(\d+\.\d+\.\d+\.\d+)$/); // ::ffff:1.2.3.4 这类按 IPv4 算
  if (dotted) return dotted[1];
  const hexMapped = raw.match(/^(?:::|(?:0{1,4}:){5})ffff:([0-9a-f]{1,4}):([0-9a-f]{1,4})$/); // 十六进制写法
  if (hexMapped) {
    const n = (parseInt(hexMapped[1], 16) << 16) | parseInt(hexMapped[2], 16);
    return `${(n >>> 24) & 255}.${(n >>> 16) & 255}.${(n >>> 8) & 255}.${n & 255}`;
  }
  // IPv6 只取前 64 位：一个用户通常拿到整段 /64，逐个地址计数等于不限
  const [head, tail] = raw.split("::");
  const h = head ? head.split(":") : [];
  const t = tail ? tail.split(":") : [];
  const groups = tail === undefined ? h : [...h, ...Array(Math.max(0, 8 - h.length - t.length)).fill("0"), ...t];
  return groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, "")).join(":") + "::/64";
}

/** 原子领一个名额：一条带条件的 upsert，已满则不更新、不返回行。 */
export async function takeSlot(db, key, cap, windowMs, now) {
  const bucket = Math.floor(now / windowMs);
  const row = await db
    .prepare(
      `INSERT INTO otp_codes (email, code_hash, expires_at, attempts, created_at)
       VALUES (?, '', ?, 1, ?)
       ON CONFLICT(email) DO UPDATE SET attempts = attempts + 1 WHERE attempts < ?
       RETURNING attempts`
    )
    .bind(`rl:${key}:${bucket}`, (bucket + 1) * windowMs, now, cap)
    .first();
  return Boolean(row);
}

/** 同时领「小时」和「天」两个窗口的名额；任一已满返回对应窗口名，否则返回 null。 */
export async function takeHourDay(db, key, hourCap, dayCap, now) {
  if (!(await takeSlot(db, `${key}:h`, hourCap, HOUR_MS, now))) return "hour";
  if (!(await takeSlot(db, `${key}:d`, dayCap, DAY_MS, now))) return "day";
  return null;
}

export async function setLock(db, emailKey, durationMs, now) {
  await db
    .prepare(
      `INSERT INTO otp_codes (email, code_hash, expires_at, attempts, created_at)
       VALUES (?, '', ?, 0, ?)
       ON CONFLICT(email) DO UPDATE SET expires_at = MAX(expires_at, excluded.expires_at)`
    )
    .bind(`rl:lock:${emailKey}`, now + durationMs, now)
    .run();
}

export async function isLocked(db, emailKey, now) {
  const row = await db
    .prepare("SELECT expires_at FROM otp_codes WHERE email = ? AND expires_at > ?")
    .bind(`rl:lock:${emailKey}`, now)
    .first();
  return Boolean(row);
}
