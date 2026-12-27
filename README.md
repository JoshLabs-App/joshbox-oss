# JoshBox

[English](#english) · [中文](#中文)

## English

A featherweight, on-demand cross-platform toolbox (macOS native SwiftUI + Windows WebView2 shell) with a cross-device cloud clipboard and a curated app-installer library. Tools load only when opened; closing the window quits the process (0% idle CPU).

### Run / build

```bash
./Scripts/build_app.sh        # macOS app -> build/JoshBox.app
./Scripts/build_windows.sh    # Windows single-file exe
swift test                    # Swift unit tests (macOS)
node --check SyncWorker/src/index.js   # sync backend syntax check
```

The cloud-clipboard backend is a Cloudflare Worker + D1 in `SyncWorker/`.
This snapshot ships placeholder values (`joshbox-sync.example.com`,
`YOUR_D1_DATABASE_ID`, `noreply@example.com`) — deploy your own Worker and
point the client at it in Settings before using sync.

The `Modules/` catalog entries are launcher pages/links to separate products; no other product's core code is included here.

### License & trademark

Code is open source under the [MIT License](LICENSE) © 2026 JoshLabs.
The names “JoshBox” and “JoshLabs”, and the app icons / store artwork,
are trademarks / brand assets of JoshLabs and are **not** licensed under MIT —
forks must use their own name and artwork. Content/data you process with this
software remains its owners'.

## 中文

极轻、按需加载的跨平台工具箱（macOS 原生 SwiftUI + Windows WebView2 薄壳），带跨设备云剪贴板与常用软件装机库。工具打开才加载，关窗即退出进程，静置 0% CPU。

### 运行 / 构建

```bash
./Scripts/build_app.sh        # macOS 应用 -> build/JoshBox.app
./Scripts/build_windows.sh    # Windows 单文件 exe
swift test                    # Swift 单元测试（macOS）
node --check SyncWorker/src/index.js   # 同步后端语法检查
```

云剪贴板后端是 `SyncWorker/` 里的 Cloudflare Worker + D1。本快照里是占位值
（`joshbox-sync.example.com`、`YOUR_D1_DATABASE_ID`、`noreply@example.com`）——
使用同步前请部署你自己的 Worker，并在设置里把客户端指向它。

`Modules/` 里的目录条目只是指向独立产品的启动页/链接，本仓不包含其它产品的核心代码。

### 许可证与商标

代码以 [MIT 许可证](LICENSE) 开源 © 2026 JoshLabs。
“JoshBox”与“JoshLabs”名称、应用图标与商店素材是 JoshLabs 的商标/品牌资产，
**不在** MIT 授权范围内——fork 请使用自己的名称与素材。
你用本软件处理的内容/数据版权仍归其权利人。

---

See also: [SECURITY.md](SECURITY.md) · [CONTRIBUTING.md](CONTRIBUTING.md)

---

## Project notes / 项目说明（原文）

# JoshBox

极轻、极小、极快、架构级防出错的跨平台瑞士军刀与多机共享云剪贴板（macOS 纯原生 SwiftUI + Windows 原生 WebView2 薄壳 + Cloudflare `$0` 边缘底座）。

## 核心设计哲学与原语

1. **零后台常驻、静置 0.0% CPU**：关闭窗口即彻底退出进程；主界面移除一切无意义后台秒表定时器，静置重绘次数为 `0`，内存按需降采样释放。
2. **彻底告别「伪安装」与 WebKit 内存膨胀**：
   - `builtin`（免装即用瞬时指令）：`keep-awake`、`build-cleaner`（含路径红线拦截与移入废纸篓恢复）、`disk-cleaner` 内置于主包，0 秒即点即用，同时支持在线静默热更新。
   - `native`（纯原生微工具）：如 `Selah` 安静小憩倒计时器，纯 SwiftUI 渲染，`0 MB` WebKit 子进程开销。
   - `link`（官方产品直达工作台）：零下载展示特性、直达官网 / 应用商店或复制分享。
   - `app`（独立子应用 `>200 KB`）：如 `PhotoPorterMac.app`、`JOSH本机资源负载.app`，按需下载至 `~/Applications/JoshBox/`，更新/卸载前自动检测运行态防止 `CS_KILL` 崩溃。
3. **七重防出错护栏（By-Design Reliability）**：
   - **Ed25519 + SHA-256 双重供应链校验**：[Scripts/sign_catalog.swift](Scripts/sign_catalog.swift) 对 `catalog.json` 签发 Ed25519 数字签名，主壳内置公钥验签通过后才信任包哈希。
   - **单条坏数据隔离 (`LossyDecodableArray`) 与向后兼容枚举**：未知未来模块类型或单条损坏记录自动隔离降级，绝不连坐整份目录。
   - **独立进程组 (`POSIX_SPAWN_SETPGROUP`) 与 50ms 节流日志**：停止任务或退出面板时连同整棵子进程树安全回收（零孤儿进程），异步排空管道根治 `>64 KB` 提权输出死锁。
   - **硬件/账户绑定凭据加密**：macOS 采用 `Keychain`，Windows 采用系统 `crypt32.dll` **DPAPI (`CryptProtectData`)** 加密存储登录凭证，磁盘零明文 Token。
   - **崩溃安全原子写入**：双端本地配置与状态均采用 `写入同目录临时文件 -> fsync -> 原子替换`。
   - **LWW + Tombstone 多机状态同步**：带时间戳墓碑合并与本地 `sync_journal.json` 断网补偿，根治「卸载模块后一同步又自动重装」的幽灵复活问题。
   - **零拷贝流式图片与 D1 配额保护**：Windows 端通过 `joshbox` 自定义流协议 `/blob/<id>` 直出图片（淘汰 16MB Base64 JS 注入），基于 `GetClipboardSequenceNumber()` 零锁检测剪贴板变化；`SyncWorker` 支持 SHA-256 秒传去重并将 `sessions.last_seen_at` 写操作节流至 `1 次/小时`。
4. **三层零打扰自动无感更新（Stale-While-Revalidate + 关窗/NTFS 原子换新）**：
   - **第 1 层（目录与装机软件库）**：0ms 先秒开本地缓存，启动 1.5s–2s 后后台携 `ETag` 静默比对最新 `catalog.json` 与装机清单。
   - **第 2 层（已装子模块热更新）**：默认开启静默更新，仅在目标模块空闲未运行时后台下载、校验 SHA-256 并原子替换（运行中自动避让防 `CS_KILL`）。
   - **第 3 层（双端主程序无感自更新）**：macOS 后台静默暂存 `JoshBox-macOS.app.zip`，经 `Ed25519 + SHA-256 + codesign --strict + TeamIdentifier` 三重验签后于关闭窗口退出时自动原子替换（或底部状态栏一键重启生效）；Windows 后台校验公钥与 PE + SHA-256 后利用 NTFS `.exe.old` 原位替换，下次打开即最新版且启动自动清理旧文件。

## 快速构建与验证

```bash
# 1. 构建极轻 macOS 主壳 (build/JoshBox.app) 与 Ed25519 签名目录 (dist/catalog.json)
./Scripts/build_app.sh

# 2. 交叉编译 Windows 64 位单文件程序 (build/JoshBox-Windows.exe)
./Scripts/build_windows.sh

# 3. 校验 SyncWorker 语法
node --input-type=module --check < SyncWorker/src/index.js
```

---

**JoshBox 官网 / Official site: [https://joshlabs.app/joshbox/](https://joshlabs.app/joshbox/)** · Built by [JoshLabs](https://joshlabs.app)
