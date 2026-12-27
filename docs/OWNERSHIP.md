# JoshBox 目录归属表（AI 友好架构，D-267）

动代码前先读本表：确认改动落在哪条功能线，一个会话只动一条线。

| 目录 | 功能线 | 说明 |
| :--- | :--- | :--- |
| `Sources/JoshBox/` | macOS 主壳 | 主窗口、模块商店、云剪贴板客户端、账号同步 |
| `Sources/JoshBoxAudience/` | 工具可见范围 | `audience` 规则 + 主人判定（纯逻辑，单测 `Tests/JoshBoxAudienceTests`）；Windows 对应 `Windows/src/owner.rs` |
| `Sources/OMBUsageMonitorCore/` · `Sources/OMBUsageMonitor/` | 消耗监控子应用 | Core 为纯逻辑，菜单栏壳只依赖 Core |
| `Tests/` | Swift 单测 | 跟随被测 target |
| `Windows/` | Windows WebView2 薄壳（Rust） | 独立构建 `Scripts/build_windows.sh` |
| `SyncWorker/` | 同步后端（Cloudflare Worker + D1） | 登录、云剪贴板、收藏、主人端指标 |
| `Modules/` | 功能模块包 | 每个模块自带 `tool.json`，互不引用 |
| `Scripts/` | 构建 / 发布 / 门禁脚本 | 发布入口 `Scripts/release_joshlabs.sh` |
| `docs/` | 文档 | `CODE_MAP.md` 为生成文件 |

## 依赖方向（`Scripts/boundaries.config.json` 强制）
- `SyncWorker/` 不引用 `Sources/`、`Windows/`、`Modules/`、`Scripts/`。
- `Modules/` 不引用 `SyncWorker/`、`Scripts/`。
- `OMBUsageMonitorCore` 不依赖界面层（SwiftPM target 依赖保证）。
- JS 单文件 ≤800 行；门禁挂在 `npm run check`、提交前钩子、发布脚本开头。Swift / Rust 文件体积见 `docs/ARCHITECTURE.md`。

## 并行守则
1. 一个会话一条功能线；跨线改动先说明涉及哪几条。
2. 并行或重叠任务用 worktree（`git worktree add .worktrees/<名>`）。
3. 只提交自己的路径：`git commit -m "…" -- <路径>`，不还原别人的改动。
4. 生成文件不手改：`docs/CODE_MAP.md` 用 `npm run map` 刷新（不含行数 / 行号）。
5. 定时任务产物（`docs/perf/nightly` 等）不进库。
6. 不准把新违规写进 `Scripts/boundaries-baseline.json` 来过门禁。
