# JoshBox · 架构红线与巨石拆解接线图

> **四大架构红线（不可逾越）**：
> 1. **零后台常驻、关窗即退出**：主壳 `JoshBox.app` 严禁 `Timer` 后台轮询与隐藏常驻；独立子应用（如菜单栏 `OMBUsageMonitor`）仅允许 `DispatchSource` 文件事件驱动与惰性补读。
> 2. **Ed25519 + SHA-256 强校验**：在线目录 `catalog.json`（`schemaVersion: 2`）必须通过公钥验签，模块 ZIP 与自更新包必须先验 SHA-256 再解压。
> 3. **原子写入**：模块安装、自更新暂存与本地状态落盘一律先写临时路径校验通过后再原子替换（`replaceItemAt` / `.atomic`）。
> 4. **单向依赖拆巨石**：按「先立契约、单块搬家、水只往下流」拆解 `>800` 行源码文件，子视图/子服务严禁反向依赖顶层协调器；每次拆解必须通过 `npm run map:check && swift build && swift test`。

## 1. 全仓 >800 行源码巨石清单与拆解顺序

| 序 | 巨石模块（初始行数） | 目标水位 | 子模块落位与职责边界 | 状态 |
| :--- | :--- | :--- | :--- | :--- |
| **1** | `Sources/JoshBox/Views/MainView.swift`（2252 行） | ≤ 600 行（现 564 行） | `MainNavigationModels.swift`（路由枚举/断点/分类配色）<br>`MainWindowChromeHelpers.swift`（AppKit 最小窗体与拖拽光标）<br>`MainSidebarViews.swift` + `MainSidebarItemComponents.swift`（展开/收起双态边栏与行组件）<br>`MainCardsHomeView.swift`（瞬时搜索/跨端闪传条/毛玻璃卡片网格）<br>`MainToolWorkspaceContainer.swift`（模块工作区壳层/横幅/右键菜单/安装弹窗）<br>`MainBottomStatusBar.swift`（零轮询内存快照与静默更新底栏） | ✅ 已完成（4f0b878，-1688 行） |
| **2** | `Sources/JoshBox/Views/CloudClipboardView.swift`（1527 行） | ≤ 550 行（现 344 行） | `Sources/JoshBox/Views/Clipboard/`：`ClipboardChromeViews.swift` (448，分栏拖拽壳层与顶栏/筛选条)、`ClipboardHistoryFeedView.swift` (428，历史卡片流与检索列表)、`ClipboardFavoritesPane.swift` (282，常用调用句面板)、`ClipboardSheets.swift` (169，收藏编辑弹窗 + 原图灯箱) | ✅ 已完成（b8e04c7） |
| **3** | `SyncWorker/src/index.js`（1155 行） | ≤ 400 行（现 126 行） | `SyncWorker/src/`：`index.js`（17 条 HTTP 路由薄分发与 CORS）、`clipboard.js` (420，SHA-256 秒传与 R2/D1 分块读写)、`auth.js` (240，Resend OTP 与节流会话鉴权)、`favorites.js` (199，常用句 CRUD)、`sync-merge.js` (166，LWW + Tombstone 状态合并)、`shared.js` (104，公共响应与 Schema/常量) | ✅ 已完成（b8e04c7） |
| **4** | `Sources/JoshBox/Services/CloudClipboardService.swift`（1147 行） | ≤ 500 行（现 434 行） | `Sources/JoshBox/Services/Clipboard/`：`ClipboardPasteboardAndFavorites.swift` (337，系统剪贴板变更去重捕获与常用句同步)、`ClipboardRemoteAPI.swift` (306，二进制分块上传与缩略图按需拉取)、`ClipboardModels.swift` (198，模型与本地缓存编解码) | ✅ 已完成（b8e04c7） |
| **5** | `Windows/src/api.rs`（927 行） | ≤ 500 行（现 103 行） | `Windows/src/`：`clipboard_api.rs` (405，Windows 剪贴板同步 IPC)、`module_installer.rs` (230，ZIP 原子安装与目录验签)、`http_util.rs` (120，HTTP 请求与响应辅助)、`clipboard_media.rs` (102，剪贴板多媒体读写)；注：`Windows/src/ui.html`（现 2277 行）为 WebView2 单文件内嵌静态模板，按区段维护豁免拆分 | ✅ 已完成（b8e04c7） |
| **6** | `Sources/JoshBox/Services/ToolStore.swift`（801 行） | ≤ 480 行（现 401 行） | `Sources/JoshBox/Services/`：`AppLifecycleManager.swift` (318，子 `.app` 启停、`SMAppService` 登录项卸载清理与分布式通知)、`CatalogSignatureVerifier.swift` (141，`canonicalSigningPayload` 验签，载荷拼接顺序冻结禁改) | ✅ 已完成（b8e04c7） |

## 2. `MainView.swift` 首轮无损拆解契约

1. **状态真源集中**：`MainView` 唯一持有 `selection`、`searchText`、`activeTool`、`metrics`、`frequent` 与三档响应式侧边栏宽度状态机（`<480pt` 隐藏抽屉、`<660pt` 纯图标、`≥660pt` 自由拖拽 `168..380pt`）。
2. **持久化与快捷键零变更**：`@AppStorage` 键名（`joshbox.appearance`、`joshbox.sidebarWidth`、`joshbox.sidebarMode`、`joshbox.frequentExpanded`）、启动参数 `--open-clipboard` 及快捷键（`⌘K`、`⌘1`、`⌘2`、`⌘3`、`⇧⌘V`）100% 保持原样。
3. **单向数据流**：`MainNavigationModels` / `MainWindowChromeHelpers`（底层无状态契约）← `MainSidebarItemComponents` / `MainBottomStatusBar` / `MainToolWorkspaceContainer` / `MainCardsHomeView` / `MainSidebarViews`（中层纯展示与回调视图）← `MainView`（顶层状态组装）。
