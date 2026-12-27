# JoshBox Sync Worker

极轻的 Cloudflare Worker + D1 同步后端，支持：
- 6 位邮箱验证码登录（通过 Resend 发信，零密码）
- 多台 Mac 同时在线（每台设备独立 Token，互不踢下线）
- 已安装模块清单与各模块参数配置云同步
- **跨设备云剪贴板**（支持文字、图片、任意文件 ≤ 12 MB；默认 D1 分片存储零额外配置，可选绑定 R2 `CLIPBOARD_BUCKET`）

## 部署步骤

```bash
cd SyncWorker

# 1. 创建 D1 数据库（把返回的 database_id 填入 wrangler.toml）
npx wrangler d1 create joshbox-sync

# 2. 初始化数据表
npx wrangler d1 execute joshbox-sync --remote --file=./schema.sql

# 3. 配置 Resend 发信密钥（用于发送 6 位邮箱验证码）
npx wrangler secret put RESEND_API_KEY

# 4. 部署 Worker（可绑定自定义域名如 sync.joshbox.joshlabs.app）
npx wrangler deploy
```

## 登录防爆破（2026-12-23）

数字全部在 `src/rate-limit.js` 的 `LIMITS`，计数落在已有的 `otp_codes` 表（键以 `rl:` 开头、不含 `@`，每日 04:00 清理任务顺带清掉），不加表、不加字段。

| 项目 | 上限 | 超限后 |
|---|---|---|
| 一个验证码可试次数 | 5 次，没用满时重发不清零；用满后重发的新码从 0 重数。上一个码过期后重发也会清零，所以同一邮箱短时间内最多可连试 9 次（旧码 4 次 + 新码 5 次），仍受每小时 10 次、每天 30 次限制 | 锁 15 分钟（锁期间不能输，锁到期后新码可以输） |
| 同一邮箱试码 | 每小时 10 次、每天 30 次 | 分别锁 1 小时、6 小时 |
| 同一来源试码 | 每小时 60 次、每天 200 次 | 返回 429 |
| 发码间隔 | 同一邮箱 45 秒（原有） | 返回 429 |
| 同一邮箱发码 | 每小时 6 封、每天 20 封 | 返回 429 |
| 同一来源发码 | 每小时 20 封、每天 60 封 | 返回 429 |

这个邮箱当前没有有效验证码时，验证请求不占邮箱名额、不上锁，直接返回「验证码已过期，请重新获取」（来源名额照常计）；上一个码已过期时重发，次数清零。邮箱长度上限 254。锁定提示为「尝试次数过多，请稍后再试，或直接点登录邮件里的「确认登录」按钮」。

同一来源按 IPv4 原样、IPv6 前 64 位、映射地址按 IPv4 算。锁只拦「输验证码」这条路，邮件里的「确认登录」链接不受锁影响。窗口按整点 / 整天（UTC）划分。测试：`npm run test:sync`。

### 上线登录防爆破这一版的步骤（这一轮只写不执行）

1. 部署前预检（只读，不改数据）：以第二条语句为准。第一条只是看版本号：`npx wrangler d1 execute joshbox-sync --remote --command "SELECT sqlite_version()"`，线上报 not authorized 属正常，可以跳过。第二条是一条匹配不到任何行的更新：`npx wrangler d1 execute joshbox-sync --remote --command "UPDATE otp_codes SET attempts = attempts + 1 WHERE email = 'rl:precheck-none' RETURNING attempts"`。第二条不报错并返回 0 行即通过，说明线上支持这次第一次用到的 `RETURNING` 写法。
2. 部署：`npx wrangler deploy`（库结构没变，不需要建表）。
3. 探活：`GET https://joshbox-sync.example.com/v1/health` 应返回 200。
4. 对一个没发过码的测试地址发一次验证请求（`POST /v1/auth/verify-code`，邮箱填一个没发过码的地址，验证码填 123456），应返回 400「验证码已过期，请重新获取」，而不是 500。
5. 出现 500 立即回滚：`npx wrangler rollback`。库结构没变，回滚不用处理数据；库里的 `rl:` 行会自己过期，也可以留着。
6. 部署后必做，且只能由 JOSHUA 本人做（工人读不了他的邮箱）：部署后立刻用自己的邮箱走一遍「发码、故意输错一次、再输对」。输错那次应是 400「验证码错误」，出现 500 立即回滚（第 4 步走不到「试码计次」那条语句，只有这一步能走到）。

## 已知取舍

登录防爆破这一轮明确不做、或改动前就有的事项，逐条记在 `docs/OPEN-ITEMS.md`（验证码等时比较、来源哈希加密钥、登录接口跨域、报错原文返回、邮件链接登录后验证码仍有效、没有全局发信上限）。
