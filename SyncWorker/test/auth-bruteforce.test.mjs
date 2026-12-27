// node --test SyncWorker/test —— 登录验证码防爆破。D1 用 node:sqlite 内存库模拟，发信走 DEV_MODE（不发真实邮件、不连线上库）。
import test from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import worker from "../src/index.js";
import { clientIp } from "../src/rate-limit.js";

// 任何真实外呼都直接失败：证明测试没有发真实邮件
globalThis.fetch = async () => { throw new Error("测试里不允许真实网络请求"); };
console.log = () => {};

function fakeD1() {
  const db = new DatabaseSync(":memory:");
  db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
  const stmt = (sql, args = []) => ({
    bind: (...a) => stmt(sql, a),
    first: async () => db.prepare(sql).get(...args) ?? null,
    all: async () => ({ results: db.prepare(sql).all(...args) }),
    run: async () => { const r = db.prepare(sql).run(...args); return { meta: { changes: Number(r.changes) } }; },
  });
  return { raw: db, prepare: (sql) => stmt(sql), batch: async (list) => Promise.all(list.map((s) => s.run())) };
}
const env = () => ({ DB: fakeD1(), DEV_MODE: "1" });

const realNow = Date.now;
let clock = null;
const setClock = (t) => { clock = t; Date.now = () => clock; };
test.afterEach(() => { Date.now = realNow; clock = null; });

const call = async (e, path, body, ip = "9.9.9.9") => {
  const res = await worker.fetch(
    new Request("https://x.test" + path, { method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": ip }, body: JSON.stringify(body) }),
    e, {}
  );
  return { status: res.status, body: await res.json() };
};
const send = (e, email = "a@b.co", ip) => call(e, "/v1/auth/request-code", { email, deviceName: "测试Mac" }, ip);
const verify = (e, code, email = "a@b.co", ip) => call(e, "/v1/auth/verify-code", { email, code, deviceId: "d1" }, ip);
const wrongOf = (right) => (right === "000000" ? "111111" : "000000");
const attemptsOf = (e, email = "a@b.co") => e.DB.raw.prepare("SELECT attempts FROM otp_codes WHERE email = ?").get(email)?.attempts;

test("正常登录：发码、输对、登录成功", async () => {
  const e = env();
  const s = await send(e);
  assert.equal(s.status, 200);
  const r = await verify(e, s.body.devCode);
  assert.equal(r.status, 200);
  assert.ok(r.body.token);
  assert.equal(r.body.email, "a@b.co");
});

test("正常登录：输错一次再输对仍可登录；输对的码只能用一次", async () => {
  const e = env();
  const s = await send(e);
  assert.equal((await verify(e, wrongOf(s.body.devCode))).status, 400);
  assert.equal((await verify(e, s.body.devCode)).status, 200);
  assert.equal((await verify(e, s.body.devCode)).status, 400);
});

test("并发提交错误验证码：最多只能试 5 次", async () => {
  const e = env();
  setClock(1_800_000_000_000);
  const s = await send(e);
  const bad = wrongOf(s.body.devCode);
  // 每个请求换一个来源，排除来源限流的干扰，只测「次数判断」本身
  const results = await Promise.all(Array.from({ length: 40 }, (_, i) => verify(e, bad, "a@b.co", `10.0.0.${i}`)));
  const judged = results.filter((r) => r.status === 400 && r.body.error === "验证码错误").length;
  assert.equal(judged, 5, `并发下被判了 ${judged} 次错误，应恰好 5 次`);
  assert.equal(attemptsOf(e), 5);
  // 上限用完后，连输对的码也不再受理
  assert.equal((await verify(e, s.body.devCode, "a@b.co", "10.9.9.9")).status, 429);
});

test("重发验证码不清零已试次数", async () => {
  const e = env();
  setClock(1_800_000_000_000);
  const s1 = await send(e);
  for (let i = 0; i < 3; i++) await verify(e, wrongOf(s1.body.devCode));
  setClock(clock + 60_000); // 过了 45 秒冷却
  const s2 = await send(e);
  assert.equal(s2.status, 200);
  assert.equal(attemptsOf(e), 3, "重发后次数被清零了");
  for (let i = 0; i < 2; i++) assert.equal((await verify(e, wrongOf(s2.body.devCode))).status, 400);
  // 累计已经试满 5 次：新码输对也不行，且换了码也拿不到新的 5 次
  assert.equal((await verify(e, s2.body.devCode)).status, 429);
});

test("用满次数锁 15 分钟，到期后重新发码可正常登录；锁期间邮件确认登录不受影响", async () => {
  const e = env();
  setClock(1_800_000_000_000);
  const s1 = await send(e);
  for (let i = 0; i < 5; i++) await verify(e, wrongOf(s1.body.devCode));
  setClock(clock + 5 * 60_000);
  assert.equal((await verify(e, s1.body.devCode)).status, 429);
  // 锁期间点邮件里的确认链接这条路仍通
  await call(e, "/v1/auth/link-confirm", { token: s1.body.devLinkToken, pick: s1.body.pick });
  const polled = await call(e, "/v1/auth/verify-code", { email: "a@b.co", pendingId: s1.body.pendingId, deviceId: "d9" });
  assert.equal(polled.status, 200);
  setClock(clock + 11 * 60_000); // 共 16 分钟，锁已过
  const s2 = await send(e);
  assert.equal(s2.status, 200);
  const r = await verify(e, s2.body.devCode);
  assert.equal(r.status, 200);
  assert.ok(r.body.token);
});

test("同一邮箱一天总尝试数有上限（每小时多次重发也绕不过）", async () => {
  const e = env();
  const start = 1_800_000_000_000 - (1_800_000_000_000 % 86_400_000); // 当天 0 点
  let wrong = 0;
  for (let hour = 0; hour < 24; hour++) {
    for (let round = 0; round < 2; round++) {
      setClock(start + hour * 3_600_000 + round * 20 * 60_000 + 1000);
      const ip = `7.7.${hour}.${round}`; // 每轮换来源，排除来源限流的干扰
      const s = await send(e, "a@b.co", ip);
      if (s.status !== 200) continue;
      for (let i = 0; i < 6; i++) {
        const r = await verify(e, wrongOf(s.body.devCode), "a@b.co", ip);
        if (r.status === 400 && r.body.error === "验证码错误") wrong++;
      }
    }
  }
  assert.ok(wrong <= 30, `一天内被判了 ${wrong} 次错误，超过上限 30`);
  assert.ok(wrong >= 20, `限流过紧：一天只让试了 ${wrong} 次`);
});

test("同一邮箱每小时试码总数有上限", async () => {
  const e = env();
  const start = 1_800_000_000_000 - (1_800_000_000_000 % 3_600_000);
  let wrong = 0;
  for (let round = 0; round < 6; round++) {
    setClock(start + round * 5 * 60_000 + 1000);
    const s = await send(e, "a@b.co", `6.6.6.${round}`);
    if (s.status !== 200) continue;
    for (let i = 0; i < 5; i++) {
      const r = await verify(e, wrongOf(s.body.devCode), "a@b.co", `6.6.6.${round}`);
      if (r.status === 400 && r.body.error === "验证码错误") wrong++;
    }
  }
  assert.ok(wrong <= 10, `一小时内被判了 ${wrong} 次错误，超过上限 10`);
});

test("发码接口：同一邮箱每小时最多 6 封", async () => {
  const e = env();
  setClock(1_800_000_000_000 - (1_800_000_000_000 % 3_600_000));
  let ok = 0;
  for (let i = 0; i < 12; i++) {
    setClock(clock + 50_000); // 每次都过了 45 秒冷却，只看总量上限
    const r = await send(e, "a@b.co", `5.5.5.${i}`);
    if (r.status === 200) ok++; else assert.equal(r.status, 429);
  }
  assert.equal(ok, 6);
});

test("发码接口：同一来源对不同邮箱每小时最多 20 封", async () => {
  const e = env();
  setClock(1_800_000_000_000);
  let ok = 0;
  for (let i = 0; i < 40; i++) {
    const r = await send(e, `user${i}@b.co`, "4.4.4.4");
    if (r.status === 200) ok++; else assert.equal(r.status, 429);
  }
  assert.equal(ok, 20);
  // 换个来源不受影响
  assert.equal((await send(e, "other@b.co", "4.4.4.5")).status, 200);
});

test("验证接口：同一来源每小时最多试 60 次", async () => {
  const e = env();
  setClock(1_800_000_000_000);
  let judged = 0;
  for (let i = 0; i < 100; i++) {
    const r = await verify(e, "123456", `u${i}@b.co`, "3.3.3.3");
    if (r.status === 400) judged++; else assert.equal(r.status, 429);
  }
  assert.equal(judged, 60);
});

test("错误提示不泄露邮箱是否注册（已注册与未注册的返回逐字一致）", async () => {
  const e = env();
  setClock(1_800_000_000_000); // 先固定时钟：后面发的码在循环里仍有效，循环才会真的打到上限
  const s = await send(e, "known@b.co");
  await verify(e, s.body.devCode, "known@b.co"); // known@b.co 现在有会话（已注册）
  const a = await verify(e, "123456", "known@b.co", "2.2.2.1");
  const b = await verify(e, "123456", "never@b.co", "2.2.2.2");
  assert.deepEqual(a, b);
  // 发码：已注册 / 未注册返回结构一致
  const x = await send(e, "known@b.co", "2.2.2.3");
  const y = await send(e, "never@b.co", "2.2.2.4");
  assert.deepEqual(Object.keys(x.body).sort(), Object.keys(y.body).sort());
  // 触发限流后的提示对两种邮箱也一样
  for (let i = 0; i < 12; i++) {
    await verify(e, "123456", "known@b.co", `2.3.${i}.1`);
    await verify(e, "123456", "never@b.co", `2.3.${i}.2`);
  }
  const lockedKnown = await verify(e, "123456", "known@b.co", "2.4.0.1");
  const lockedNever = await verify(e, "123456", "never@b.co", "2.4.0.2");
  assert.equal(lockedKnown.status, 429, "循环没有真的打到上限");
  assert.equal(lockedNever.status, 429, "循环没有真的打到上限");
  assert.deepEqual(lockedKnown, lockedNever);
});

test("限流计数行不会和真实邮箱的验证码行撞键，也会被每日清理删掉", async () => {
  const e = env();
  setClock(1_800_000_000_000);
  await send(e);
  for (let i = 0; i < 3; i++) await verify(e, "123456");
  const rows = e.DB.raw.prepare("SELECT email FROM otp_codes").all().map((r) => r.email);
  assert.ok(rows.some((k) => k.startsWith("rl:")));
  assert.ok(rows.filter((k) => !k.startsWith("rl:")).every((k) => k.includes("@")));
  // 发码 1 分钟后跑清理：真实验证码行和计数行都还在
  setClock(clock + 60_000);
  await worker.scheduled({}, e);
  const after = e.DB.raw.prepare("SELECT email FROM otp_codes").all().map((r) => r.email);
  assert.deepEqual(after.sort(), rows.sort());
  setClock(clock + 3 * 86_400_000);
  await worker.scheduled({}, e);
  assert.equal(e.DB.raw.prepare("SELECT COUNT(*) AS n FROM otp_codes").get().n, 0);
});

test("输错 5 次被锁：锁期间重发的新码，锁到期后输对即可登录", async () => {
  const e = env();
  const t0 = 1_800_000_000_000;
  setClock(t0);
  const s1 = await send(e);
  for (let i = 0; i < 5; i++) assert.equal((await verify(e, wrongOf(s1.body.devCode))).status, 400);
  setClock(t0 + 8 * 60_000);
  const s2 = await send(e); // 第 8 分钟重发
  assert.equal(s2.status, 200);
  setClock(t0 + 9 * 60_000);
  assert.equal((await verify(e, s2.body.devCode)).status, 429); // 锁期间仍拦住
  setClock(t0 + 15 * 60_000 + 1000);
  const r = await verify(e, s2.body.devCode); // 第 15 分钟零 1 秒
  assert.equal(r.status, 200);
  assert.ok(r.body.token);
});

const ipReq = (ip) => clientIp(new Request("https://x.test", { headers: ip === null ? {} : { "cf-connecting-ip": ip } }));

test("来源归并：IPv4 原样；IPv6 取前 64 位；映射地址按 IPv4；没有请求头归同一桶", () => {
  assert.equal(ipReq("1.2.3.4"), "1.2.3.4");
  assert.equal(ipReq("::ffff:1.2.3.4"), ipReq("1.2.3.4"));
  assert.equal(ipReq("::FFFF:1.2.3.4"), ipReq("1.2.3.4"));
  assert.equal(ipReq("::ffff:102:304"), ipReq("1.2.3.4"));
  assert.equal(ipReq("2001:db8:1:2::1"), ipReq("2001:db8:1:2:ffff::9"));
  assert.equal(ipReq("2001:0db8:0001:0002:0:0:0:1"), ipReq("2001:db8:1:2::1"));
  assert.notEqual(ipReq("2001:db8:1:3::1"), ipReq("2001:db8:1:2::1"));
  assert.notEqual(ipReq("2001:db8:1:2::1"), ipReq("1.2.3.4"));
  assert.equal(ipReq(null), ipReq(null));
  assert.equal(ipReq(""), ipReq(null));
  // 畸形输入不抛错，结果是字符串
  for (const bad of ["::", "fe80::1%eth0", "1::2::3", "abc", "0:0:0:0:0:ffff:102:304"]) {
    assert.equal(typeof ipReq(bad), "string", bad);
  }
  assert.equal(ipReq("0:0:0:0:0:ffff:102:304"), "1.2.3.4");
});

test("发码限流对 IPv6 有效：同一个 /64 里换地址绕不过，另一个 /64 不受影响", async () => {
  const e = env();
  setClock(1_800_000_000_000);
  let ok = 0;
  for (let i = 0; i < 40; i++) {
    const ip = i % 2 ? `2001:db8:1:2::${i}` : `2001:db8:1:2:ffff::${i}`;
    const r = await send(e, `v6u${i}@b.co`, ip);
    if (r.status === 200) ok++; else assert.equal(r.status, 429);
  }
  assert.equal(ok, 20);
  assert.equal((await send(e, "v6other@b.co", "2001:db8:1:3::1")).status, 200);
  // 映射地址与 IPv4 共用名额
  let ok4 = 0;
  for (let i = 0; i < 30; i++) {
    const r = await send(e, `m${i}@b.co`, i % 2 ? "::ffff:8.8.8.8" : "8.8.8.8");
    if (r.status === 200) ok4++;
  }
  assert.equal(ok4, 20);
});

test("同一个对的码并发提交两次，只有一次登录成功", async () => {
  const e = env();
  const s = await send(e);
  const rs = await Promise.all([verify(e, s.body.devCode, "a@b.co", "1.1.1.1"), verify(e, s.body.devCode, "a@b.co", "1.1.1.2")]);
  assert.equal(rs.filter((r) => r.status === 200).length, 1);
  assert.equal(e.DB.raw.prepare("SELECT COUNT(*) AS n FROM sessions").get().n, 1);
});

test("输对后「只能用一次」拿不到删除结果时，默认不放行", async () => {
  const e = env();
  const real = e.DB;
  e.DB = {
    ...real,
    prepare: (sql) => {
      const st = real.prepare(sql);
      if (!sql.startsWith("DELETE FROM otp_codes WHERE email = ? AND code_hash")) return st;
      return { bind: (...a) => { const b = st.bind(...a); return { run: async () => { await b.run(); return {}; } }; } };
    },
  };
  const s = await send(e);
  assert.notEqual((await verify(e, s.body.devCode)).status, 200);
});

test("没有有效验证码的邮箱：连发 40 次验证不占邮箱名额、不上锁，之后正常发码登录", async () => {
  const e = env();
  setClock(1_800_000_000_000);
  for (let i = 0; i < 40; i++) {
    const r = await verify(e, "123456", "victim@b.co", "11.0.0.1");
    assert.equal(r.status, 400);
    assert.equal(r.body.error, "验证码已过期，请重新获取");
  }
  const s = await send(e, "victim@b.co", "11.0.0.2");
  assert.equal(s.status, 200);
  const r = await verify(e, s.body.devCode, "victim@b.co", "11.0.0.2");
  assert.equal(r.status, 200);
  assert.ok(r.body.token);
  // 来源名额照常计：这个来源已用掉 40 次
  const left = e.DB.raw.prepare("SELECT attempts FROM otp_codes WHERE email LIKE 'rl:verify-ip:%:h:%'").get();
  assert.equal(left.attempts, 40);
});

test("锁定提示指向邮件里的「确认登录」按钮", async () => {
  const e = env();
  const s = await send(e);
  for (let i = 0; i < 5; i++) await verify(e, wrongOf(s.body.devCode));
  const r = await verify(e, s.body.devCode);
  assert.equal(r.status, 429);
  assert.equal(r.body.error, "尝试次数过多，请稍后再试，或直接点登录邮件里的「确认登录」按钮");
});

test("上一个码已过期：重发把次数清零，新码有完整的 5 次", async () => {
  const e = env();
  const t0 = 1_800_000_000_000;
  setClock(t0);
  const s1 = await send(e);
  for (let i = 0; i < 4; i++) await verify(e, wrongOf(s1.body.devCode));
  setClock(t0 + 11 * 60_000); // 码 10 分钟过期
  const s2 = await send(e);
  assert.equal(attemptsOf(e), 0);
  let judged = 0;
  for (let i = 0; i < 5; i++) if ((await verify(e, wrongOf(s2.body.devCode))).body.error === "验证码错误") judged++;
  assert.equal(judged, 5);
});

test("邮箱长度上限 254", async () => {
  const e = env();
  const long = `${"a".repeat(250)}@b.co`; // 255 个字符
  assert.equal((await send(e, long)).status, 400);
  assert.equal((await verify(e, "123456", long)).status, 400);
  const edge = `${"a".repeat(249)}@b.co`; // 254 个字符
  assert.equal(edge.length, 254);
  assert.equal((await send(e, edge)).status, 200);
});

test("触发每天上限的锁是 6 小时", async () => {
  const e = env();
  const start = 1_800_000_000_000 - (1_800_000_000_000 % 86_400_000);
  for (let hour = 0; hour < 3; hour++) {
    for (let round = 0; round < 2; round++) {
      setClock(start + hour * 3_600_000 + round * 20 * 60_000 + 1000);
      const ip = `12.${hour}.${round}.1`;
      const s = await send(e, "a@b.co", ip);
      for (let i = 0; i < 5; i++) await verify(e, wrongOf(s.body.devCode), "a@b.co", ip);
    }
  }
  const t = start + 3 * 3_600_000 + 1000;
  setClock(t);
  const s = await send(e, "a@b.co", "12.9.9.1");
  assert.equal((await verify(e, wrongOf(s.body.devCode), "a@b.co", "12.9.9.1")).status, 429); // 第 31 次
  const lock = e.DB.raw.prepare("SELECT MAX(expires_at) AS u FROM otp_codes WHERE email LIKE 'rl:lock:%'").get().u;
  assert.equal(lock, t + 6 * 3_600_000);
});
