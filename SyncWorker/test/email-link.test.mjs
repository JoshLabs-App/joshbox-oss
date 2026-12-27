// node --test SyncWorker/test —— 用 node:sqlite 模拟 D1，走真实 Worker fetch 路由
import test from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import worker from "../src/index.js";
import { pickNumbers } from "../src/email-link.js";

function fakeD1() {
  const db = new DatabaseSync(":memory:");
  db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
  const stmt = (sql, args = []) => ({
    bind: (...a) => stmt(sql, a),
    first: async () => db.prepare(sql).get(...args) ?? null,
    all: async () => ({ results: db.prepare(sql).all(...args) }),
    run: async () => { const r = db.prepare(sql).run(...args); return { meta: { changes: Number(r.changes) } }; },
  });
  return { prepare: (sql) => stmt(sql), batch: async (list) => Promise.all(list.map((s) => s.run())) };
}
const env = () => ({ DB: fakeD1(), DEV_MODE: "1" });
const call = async (e, path, body, method = "POST") => {
  const res = await worker.fetch(new Request("https://x.test" + path, { method, headers: { "content-type": "application/json" }, body: body ? JSON.stringify(body) : undefined }), e, {});
  return { status: res.status, body: res.headers.get("content-type")?.includes("json") ? await res.json() : await res.text(), headers: res.headers };
};
const start = (e, email = "a@b.co") => call(e, "/v1/auth/request-code", { email, deviceName: "测试Mac" }).then((r) => r.body);
const poll = (e, pendingId) => call(e, "/v1/auth/verify-code", { email: "a@b.co", pendingId, deviceId: "d1" });
console.log = () => {};

test("三个数互不相同且含 pick", () => {
  for (let i = 0; i < 200; i++) { const { pick, choices } = pickNumbers(); assert.equal(new Set(choices).size, 3); assert.ok(choices.includes(pick)); }
});

test("只打开不确认 → 轮询 409，info 不泄露 pick", async () => {
  const e = env(); const s = await start(e);
  const info = (await call(e, "/v1/auth/link-info", { token: s.devLinkToken })).body;
  assert.equal(info.state, "pending"); assert.ok(info.choices.includes(s.pick)); assert.equal(info.pick, undefined);
  assert.match(info.email, /^a\*\*\*@b\.co$/); assert.equal(info.device, "测试Mac");
  assert.equal((await poll(e, s.pendingId)).status, 409);
});

test("点对 → 轮询登进且只一次", async () => {
  const e = env(); const s = await start(e);
  assert.equal((await call(e, "/v1/auth/link-confirm", { token: s.devLinkToken, pick: s.pick })).body.result, "ok");
  assert.equal((await call(e, "/v1/auth/link-info", { token: s.devLinkToken })).body.state, "done");
  const r = await poll(e, s.pendingId); assert.equal(r.status, 200); assert.ok(r.body.token); assert.equal(r.body.email, "a@b.co");
  assert.equal((await poll(e, s.pendingId)).status, 401);
});

test("点错 → 作废", async () => {
  const e = env(); const s = await start(e);
  const info = (await call(e, "/v1/auth/link-info", { token: s.devLinkToken })).body;
  const wrong = info.choices.find((n) => n !== s.pick);
  assert.equal((await call(e, "/v1/auth/link-confirm", { token: s.devLinkToken, pick: wrong })).body.result, "wrong");
  assert.equal((await call(e, "/v1/auth/link-confirm", { token: s.devLinkToken, pick: s.pick })).body.result, "expired");
  assert.equal((await poll(e, s.pendingId)).status, 401);
});

test("重发 → 旧链接失效；验证码兜底照常", async () => {
  const e = env(); const s1 = await start(e);
  const db = e.DB; await db.prepare("UPDATE otp_codes SET created_at = 0").run(); // 绕过 45 秒冷却
  const s2 = await start(e);
  assert.equal((await call(e, "/v1/auth/link-info", { token: s1.devLinkToken })).body.state, "expired");
  assert.equal((await call(e, "/v1/auth/link-info", { token: s2.devLinkToken })).body.state, "pending");
  const r = await call(e, "/v1/auth/verify-code", { email: "a@b.co", code: s2.devCode, deviceId: "d2" });
  assert.equal(r.status, 200); assert.ok(r.body.token);
});

test("乱码不报错；确认页安全头", async () => {
  const e = env();
  assert.equal((await call(e, "/v1/auth/link-info", { token: "garbage" })).body.state, "expired");
  assert.equal((await call(e, "/v1/auth/link-info", {})).body.state, "expired");
  assert.equal((await call(e, "/v1/auth/link-confirm", { token: "x".repeat(43), pick: 11 })).body.result, "expired");
  assert.equal((await poll(e, "garbage")).status, 401);
  const page = await call(e, "/v1/auth/confirm", null, "GET");
  assert.equal(page.status, 200); assert.match(page.headers.get("content-security-policy"), /frame-ancestors 'none'/);
  assert.equal(page.headers.get("cache-control"), "private, no-store");
});
