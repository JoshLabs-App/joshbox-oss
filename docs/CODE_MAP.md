# JoshBox 全局代码导航地图（自动生成）

> 由 `Scripts/gen-code-map.mjs` 自动扫描源码生成（运行 `npm run map` 毫秒级刷新；每次 `git commit` 由 `pre-commit` 钩子自动对齐；云端 CI 执行 `node Scripts/gen-code-map.mjs --check` 门禁）。
> **使用铁律**：改代码前先查本表定位文件与符号名，用 `rg -n` 搜符号后分段读取（本表不写行数 / 行号，避免每次编辑都产生改动），严禁盲目整读大文件。架构红线与拆巨石契约见 `docs/ARCHITECTURE.md`。

---

## 1. 核心业务域直达路由表

| 业务域 | 核心源码入口 | 关联服务 / 后端 / 模块 | 验证命令 |
| :--- | :--- | :--- | :--- |
| **macOS 原生主壳与响应式边栏** | `Sources/JoshBox/JoshBoxApp.swift`<br>`Sources/JoshBox/Views/MainView.swift`<br>`Sources/JoshBox/Views/MainSidebarViews.swift`<br>`Sources/JoshBox/Views/MainCardsHomeView.swift` | `MainNavigationModels.swift` · `MainToolWorkspaceContainer.swift` · `MainBottomStatusBar.swift` · `FrequentToolsStore.swift` · `AppMetricsMonitor.swift` | `swift build` |
| **模块商店 · Ed25519 验签 · 原子安装** | `Sources/JoshBox/Services/ToolStore.swift`<br>`Sources/JoshBox/Models/ToolModels.swift` | `Scripts/package_modules.sh` · `Scripts/sign_catalog.swift` · `Modules/*/tool.json` · `HostAutoUpdater.swift` | `swift build` |
| **跨端云剪贴板 & 多机状态同步** | `Sources/JoshBox/Views/CloudClipboardView.swift`<br>`Sources/JoshBox/Views/AccountSyncSheet.swift` | `Sources/JoshBox/Services/CloudClipboardService.swift` · `SyncClient.swift` · `SyncWorker/src/index.js` · `SyncWorker/schema.sql` | `node --check SyncWorker/src/index.js` |
| **JOSH群聊消耗监控（菜单栏子应用）** | `Sources/OMBUsageMonitor/StatusBarController.swift`<br>`Sources/OMBUsageMonitor/UsagePopoverView.swift`<br>`Sources/OMBUsageMonitor/UsageViewModel.swift` | `Sources/OMBUsageMonitorCore/UsageStore.swift` · `UsageModels.swift` · `UsageService.swift` · `Modules/omb-usage-monitor/tool.json` | `swift test` |
| **Windows WebView2 原生薄壳** | `Windows/src/main.rs`<br>`Windows/src/api.rs` | `Windows/src/state.rs` · `Windows/src/updater.rs` · `Windows/src/ui.html` · `Scripts/build_windows.sh` | `./Scripts/build_windows.sh` |
| **构建打包 · 目录瘦身 · 治理门禁** | `Scripts/build_app.sh`<br>`Scripts/clean-temp.mjs`<br>`Scripts/gen-code-map.mjs` | `Scripts/pre-commit-fast.mjs` · `Scripts/install-git-hooks.mjs` · `.github/workflows/ci.yml` | `npm run map:check`<br>`npm run clean:temp` |

---

## 2. SwiftPM Targets 全景表（`Package.swift`）

| Target 名称 | 类型 | 源码路径 | 依赖 | 定义文件 |
| :--- | :--- | :--- | :--- | :--- |
| `JoshBoxAudience` | `target` | `Sources/JoshBoxAudience` | - | `Package.swift` |
| `JoshBox` | `executableTarget` | `Sources/JoshBox` | `JoshBoxAudience` | `Package.swift` |
| `OMBUsageMonitorCore` | `target` | `Sources/OMBUsageMonitorCore` | - | `Package.swift` |
| `OMBUsageMonitor` | `executableTarget` | `Sources/OMBUsageMonitor` | `OMBUsageMonitorCore` | `Package.swift` |
| `OMBUsageMonitorTests` | `testTarget` | `Tests/OMBUsageMonitorTests` | `OMBUsageMonitorCore` | `Package.swift` |
| `JoshBoxCatalogTests` | `testTarget` | `Tests/JoshBoxCatalogTests` | `JoshBox` | `Package.swift` |
| `JoshBoxAudienceTests` | `testTarget` | `Tests/JoshBoxAudienceTests` | `JoshBoxAudience` | `Package.swift` |

---

## 3. macOS Swift 源码文件与类型声明索引

### A. 主壳 `Sources/JoshBox/**`（共 38 个文件）
| 文件路径 | 顶层类型声明 |
| :--- | :--- |
| `Sources/JoshBox/JoshBoxApp.swift` | `class JoshBoxAppDelegate` · `struct JoshBoxApp` |
| `Sources/JoshBox/Models/AppTheme.swift` | `enum AppAppearance` · `enum JoshBoxPalette` · `struct ThemePalette` |
| `Sources/JoshBox/Models/ToolModels.swift` | `struct LossyDecodableArray` · `struct SemVer` · `enum AtomicFileStore` · `enum ToolKind` · `enum ToolRuntime` · `enum ToolSourceTier` · `struct LatestHostInfo` · `struct ToolActionLink` · `struct ToolHighlight` · `struct CatalogDocument` · `struct CatalogTool` · `struct InstalledToolRecord` · `struct ModuleManifest` · `struct CommandSpec` · `enum ModuleFieldType` · `struct ModuleField` · `enum ModuleActionStyle` · `struct ModuleAction` · `struct StatusResult` |
| `Sources/JoshBox/Services/ActionRunner.swift` | `struct CommandRunResult` · `class LogCoalescer` · `class ProcessGroupBox` · `class ActionRunner` |
| `Sources/JoshBox/Services/AppLifecycleManager.swift` | `enum AppLifecycleManager` |
| `Sources/JoshBox/Services/AppMetricsMonitor.swift` | `class AppMetricsMonitor` |
| `Sources/JoshBox/Services/CatalogSignatureVerifier.swift` | `enum CatalogFetchOutcome` · `enum CatalogSignatureVerifier` |
| `Sources/JoshBox/Services/Clipboard/ClipboardModels.swift` | `enum ClipboardItemKind` · `struct CloudClipboardItem` · `struct ClipboardFavorite` · `struct LocalClipboardCache` · `enum ClipboardPayloadUtils` |
| `Sources/JoshBox/Services/Clipboard/ClipboardPasteboardAndFavorites.swift` | `enum PasteboardAutoCapturePayload` · `enum PasteboardManualUploadPayload` · `enum ValidatedLocalFileResult` · `enum ClipboardPasteboardHelper` · `enum FavoriteLocalMutationOutcome` · `enum ClipboardFavoritesMutator` |
| `Sources/JoshBox/Services/Clipboard/ClipboardRemoteAPI.swift` | `enum ClipboardRemoteAPI` |
| `Sources/JoshBox/Services/CloudClipboardService.swift` | `class CloudClipboardService` |
| `Sources/JoshBox/Services/FrequentToolsStore.swift` | `class FrequentToolsStore` |
| `Sources/JoshBox/Services/HostAutoUpdater.swift` | `class HostAutoUpdater` |
| `Sources/JoshBox/Services/InputGuards.swift` | `enum InputGuards` |
| `Sources/JoshBox/Services/KeychainHelper.swift` | `enum KeychainHelper` |
| `Sources/JoshBox/Services/RecommendedAppsService.swift` | `struct RecommendedAppsDocument` · `struct RecommendedApp` · `class RecommendedAppsService` |
| `Sources/JoshBox/Services/SyncClient.swift` | `struct SyncDeviceInfo` · `struct TimestampedModuleState` · `struct TimestampedPrefState` · `struct CloudSyncState` · `struct LocalSyncJournal` · `class SyncClient` |
| `Sources/JoshBox/Services/ToolStore.swift` | `class ToolStore` |
| `Sources/JoshBox/Views/AccountSyncSheet.swift` | `struct AccountSyncSheet` |
| `Sources/JoshBox/Views/AppLauncherView.swift` | `struct AppLauncherView` |
| `Sources/JoshBox/Views/Clipboard/ClipboardChromeViews.swift` | `enum ClipboardFilter` · `struct FavoriteEditorTarget` · `enum CompactClipboardTab` · `struct ClipboardHeaderBar` · `struct ClipboardLocalModeSyncBanner` · `struct ClipboardComposerBar` · `struct ClipboardCollapsedSingleColumnView` · `struct ClipboardFavoritesSplitter` · `struct ClipboardResizeCursorArea` |
| `Sources/JoshBox/Views/Clipboard/ClipboardFavoritesPane.swift` | `struct ClipboardFavoritesSidebar` · `struct ClipboardFavoritesListContent` · `struct FavoriteSnippetCard` |
| `Sources/JoshBox/Views/Clipboard/ClipboardHistoryFeedView.swift` | `struct ClipboardBannerStack` · `struct ClipboardRecentItemsPane` · `struct ClipboardItemCard` |
| `Sources/JoshBox/Views/Clipboard/ClipboardSheets.swift` | `struct FavoriteEditorSheet` · `struct ImageLightboxSheet` |
| `Sources/JoshBox/Views/CloudClipboardView.swift` | `struct CloudClipboardView` |
| `Sources/JoshBox/Views/CommandWorkspaceView.swift` | `struct CommandWorkspaceView` |
| `Sources/JoshBox/Views/MainBottomStatusBar.swift` | `struct MainBottomStatusBar` |
| `Sources/JoshBox/Views/MainCardsHomeView.swift` | `struct MainCardsHomeView` · `struct MainInstantCloudDropStrip` · `struct GlassToolCard` |
| `Sources/JoshBox/Views/MainNavigationModels.swift` | `enum MainTreeSelection` · `enum MainSidebarDisplayMode` · `enum MainLayoutMetrics` · `enum MainCategoryStyle` |
| `Sources/JoshBox/Views/MainSidebarItemComponents.swift` | `struct SidebarPrimaryItem` · `struct SidebarFrequentToolRow` · `struct SidebarCollapsedNavIcon` · `struct SidebarCollapsedToolIcon` · `struct SidebarToolLeaf` |
| `Sources/JoshBox/Views/MainSidebarViews.swift` | `struct MainExpandedSidebarView` · `struct MainCollapsedSidebarView` |
| `Sources/JoshBox/Views/MainToolWorkspaceContainer.swift` | `struct MainToolWorkspaceContainer` · `struct MainStatusBannerStack` · `struct MainToolContextMenu` · `struct InstallSheetView` |
| `Sources/JoshBox/Views/MainView.swift` | `struct MainView` |
| `Sources/JoshBox/Views/MainWindowChromeHelpers.swift` | `struct WindowMinSizeConfigurator` · `struct ResizeCursorArea` |
| `Sources/JoshBox/Views/NativeShowcaseView.swift` | `struct NativeShowcaseView` · `struct SelahPauseTimerCard` |
| `Sources/JoshBox/Views/RecommendedAppsView.swift` | `struct RecommendedAppsView` · `struct RecommendedAppCard` |
| `Sources/JoshBox/Views/SettingsView.swift` | `struct SettingsView` |
| `Sources/JoshBox/apps-mac.json` | macOS 推荐装机软件清单正本（打包时复制进 dist 与 .app） |

### B. 消耗监控内核 `Sources/OMBUsageMonitorCore/**`（共 3 个文件）
| 文件路径 | 顶层类型声明 |
| :--- | :--- |
| `Sources/OMBUsageMonitorCore/UsageModels.swift` | `enum UsageWindow` · `enum UsageSort` · `struct Totals` · `enum CostBadge` · `enum UsageFormat` · `struct ModelUsage` · `struct GroupUsage` · `struct UsageSnapshot` · `struct GroupEntry` · `struct UsageRow` |
| `Sources/OMBUsageMonitorCore/UsageService.swift` | `class UsageService` |
| `Sources/OMBUsageMonitorCore/UsageStore.swift` | `struct BucketKey` · `struct FileCursor` · `enum UsageAttribution` · `class UsageStore` |

### C. 消耗监控菜单栏壳 `Sources/OMBUsageMonitor/**`（共 4 个文件）
| 文件路径 | 顶层类型声明 |
| :--- | :--- |
| `Sources/OMBUsageMonitor/main.swift` | `class AppDelegate` |
| `Sources/OMBUsageMonitor/StatusBarController.swift` | `class StatusBarController` |
| `Sources/OMBUsageMonitor/UsagePopoverView.swift` | `struct ScrollContentHeightKey` · `struct ChromeHeightKey` · `struct UsagePopoverView` · `struct BarMetrics` · `struct ProgressContext` · `struct UsageProgressBar` · `struct TotalsInlineStatsView` · `struct GroupRowView` · `struct ModelDetailRow` · `struct CostBadgePill` |
| `Sources/OMBUsageMonitor/UsageViewModel.swift` | `enum StatusBarDisplayMode` · `class UsageViewModel` |

---

## 4. >600 行大文件内部符号目录（用 `rg -n` 搜符号名定位）

### `Sources/OMBUsageMonitor/UsagePopoverView.swift`
- `struct ScrollContentHeightKey`
- `func reduce(...)`
- `struct ChromeHeightKey`
- `func reduce(...)`
- `struct UsagePopoverView`
- `var body: some View`
- **MARK: 顶部控制与一行总览**
- `var headerSection: some View`
- `var summaryLine: some View`
- **MARK: 群聊列表与折叠私聊/系统后台**
- `var contentSection: some View`
- `var emptyState: some View`
- `var nonGroupSection: some View`
- **MARK: 菜单栏样式设置抽屉**
- `var settingsSection: some View`
- **MARK: 底栏：开机自启 / 样式设置 / 刷新 / 退出**
- `var footerBar: some View`
- **MARK: 比例计算与消耗可视进度条**
- `struct BarMetrics`
- `struct ProgressContext`
- `func metrics(...)`
- `struct UsageProgressBar`
- `var body: some View`
- **MARK: 紧凑图标化指标行**
- `struct TotalsInlineStatsView`
- `var body: some View`
- **MARK: 群聊单行与展开明细**
- `struct GroupRowView`
- `var body: some View`
- `struct ModelDetailRow`
- `var body: some View`
- `struct CostBadgePill`
- `var body: some View`

### `Sources/JoshBox/Views/MainSidebarViews.swift`
- `struct MainExpandedSidebarView`
- `var body: some View`
- `var frequentSectionExpanded: some View`
- `struct MainCollapsedSidebarView`
- `var body: some View`

### `Windows/src/main.rs`
- `enum UserEvent`
- `struct IpcRequest`
- `struct IpcResponse`
- `fn is_trusted_ipc_origin`
- `fn send_ipc_error`
- `fn apply_config_save`
- `fn safe_json_for_js`
- `fn main`
- `fn handle_ipc_action`

---

## 5. 功能模块目录（`Modules/**`，共 13 个模块）

| 模块 ID | 名称 | Kind / Runtime | 版本 | 分类 | 模块内文件 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `build-cleaner` | 清理构建产物 | `command` / `builtin` | `v1.1.1` | 磁盘清理 | `clean.sh` · `tool.json` |
| `cabinet-x` | Cabinet X 厨房设计 | `web` / `link` | `v1.1.0` | 商业与效率 | `index.html` · `tool.json` |
| `disk-cleaner` | 安全清理磁盘 | `command` / `builtin` | `v1.1.0` | 磁盘清理 | `josh_clean.py` · `run.sh` · `tool.json` · `workflow_run.py` |
| `durian-english` | 榴莲英语 Durian English | `web` / `link` | `v1.1.0` | 英语学习 | `index.html` · `tool.json` |
| `goodpro` | 好师傅 GoodPro | `web` / `link` | `v1.1.0` | 商业与效率 | `index.html` · `tool.json` |
| `jietuyi` | 截图译 | `web` / `link` | `v1.1.0` | 英语学习 | `index.html` · `tool.json` |
| `keep-awake` | 合盖常运行 | `command` / `builtin` | `v1.1.0` | 系统控制 | `run.sh` · `tool.json` |
| `omb-usage-monitor` | OMB 消耗监控 | `app` / `app` | `v1.0.0` | 系统监控 | `tool.json` |
| `openbizbooks` | OpenBizBooks 开源商用记账 | `web` / `link` | `v1.2.0` | 商业与效率 | `index.html` · `tool.json` |
| `photoporter` | PhotoPorter 收箱 | `app` / `app` | `v1.0.4` | 局域网传输 | `tool.json` |
| `selah` | Selah.my 安静小憩 | `web` / `native` | `v1.1.0` | 专注与生活 | `index.html` · `tool.json` |
| `system-monitor` | 本机资源负载 | `app` / `app` | `v1.1.0` | 系统监控 | `tool.json` |
| `unlearn-english` | 别学英语 & English +1 | `web` / `link` | `v1.1.0` | 英语学习 | `index.html` · `tool.json` |

---

## 6. SyncWorker 边缘同步路由与 D1 数据库表结构

### A. HTTP API 路由表（`SyncWorker/src/index.js`）
| 方法 | 路由路径 | 所在文件 |
| :--- | :--- | :--- |
| `GET` | `/v1/health` | `SyncWorker/src/index.js` |
| `GET` | `/api/owner/metrics` | `SyncWorker/src/index.js` |
| `POST` | `/v1/auth/request-code` | `SyncWorker/src/index.js` |
| `POST` | `/v1/auth/verify-code` | `SyncWorker/src/index.js` |
| `GET` | `/v1/auth/confirm` | `SyncWorker/src/index.js` |
| `POST` | `/v1/auth/link-info` | `SyncWorker/src/index.js` |
| `POST` | `/v1/auth/link-confirm` | `SyncWorker/src/index.js` |
| `GET` | `/v1/auth/me` | `SyncWorker/src/index.js` |
| `POST` | `/v1/auth/logout` | `SyncWorker/src/index.js` |
| `GET` | `/v1/sync/pull` | `SyncWorker/src/index.js` |
| `POST` | `/v1/sync/push` | `SyncWorker/src/index.js` |
| `GET` | `/v1/clipboard/list` | `SyncWorker/src/index.js` |
| `POST` | `/v1/clipboard/check` | `SyncWorker/src/index.js` |
| `POST` | `/v1/clipboard/items` | `SyncWorker/src/index.js` |
| `GET` | `/v1/clipboard/items/:id/blob` | `SyncWorker/src/index.js` |
| `DELETE` | `/v1/clipboard/items/:id` | `SyncWorker/src/index.js` |
| `DELETE` | `/v1/clipboard/items` | `SyncWorker/src/index.js` |
| `GET` | `/v1/clipboard/favorites` | `SyncWorker/src/index.js` |
| `POST` | `/v1/clipboard/favorites` | `SyncWorker/src/index.js` |
| `PUT / PATCH / POST` | `/v1/clipboard/favorites/:id` | `SyncWorker/src/index.js` |
| `DELETE` | `/v1/clipboard/favorites/:id` | `SyncWorker/src/index.js` |

### B. D1 数据表结构（`SyncWorker/schema.sql`）
| 表名 | 定义文件 | 主键 (PK) | 列清单 |
| :--- | :--- | :--- | :--- |
| `otp_codes` | `SyncWorker/schema.sql` | `email` | `email`, `code_hash`, `expires_at`, `attempts`, `created_at` |
| `sessions` | `SyncWorker/schema.sql` | `token_hash` | `token_hash`, `email`, `device_id`, `device_name`, `platform`, `created_at`, `last_seen_at` |
| `user_sync_state` | `SyncWorker/schema.sql` | `email` | `email`, `revision`, `installed_modules_json`, `module_prefs_json`, `module_states_json`, `pref_states_json`, `updated_at` |
| `clipboard_items` | `SyncWorker/schema.sql` | `id` | `id`, `email`, `kind`, `title`, `mime_type`, `text_content`, `content_sha256`, `size_bytes`, `chunk_count`, `r2_key`, `device_id`, `device_name`, `created_at` |
| `clipboard_chunks` | `SyncWorker/schema.sql` | `(item_id, chunk_index)` | `item_id`, `chunk_index`, `data_base64` |
| `clipboard_favorites` | `SyncWorker/schema.sql` | `id` | `id`, `email`, `title`, `text_content`, `sort_order`, `created_at`, `updated_at` |
| `email_link_logins` | `SyncWorker/schema.sql` | `pending_hash` | `pending_hash`, `pick`, `expires_at` |

---

## 7. Windows 原生薄壳（`Windows/src/**`）

| 文件路径 | 核心结构 / 职责 |
| :--- | :--- |
| `Windows/src/api.rs` | `fn auth_request_code` · `fn auth_poll_link` · `fn auth_verify_code` · `fn save_session` · `fn auth_me` · `fn auth_logout` |
| `Windows/src/apps-win.json` | Windows 常用装机软件精选清单 |
| `Windows/src/catalog_verify.rs` | `fn str_field` · `fn opt_str_field` · `fn no_separator` · `fn canonical_payload` · `fn hex_decode_exact` · `fn verify_catalog_signature` |
| `Windows/src/clipboard_api.rs` | `fn system_clipboard_sequence` · `fn system_clipboard_sequence` · `fn clipboard_list` · `fn clipboard_favorite_save` · `fn clipboard_favorite_delete` · `fn clipboard_seed_initial` |
| `Windows/src/clipboard_media.rs` | `fn sanitize_blob_id` · `fn cache_blob_to_disk` · `fn clipboard_fetch_blob` · `fn encode_rgba_image` · `fn short_timestamp` |
| `Windows/src/http_util.rs` | `fn http_agent` · `fn parse_ureq_response` · `fn percent_encode_header` · `fn sha256_hex` |
| `Windows/src/main.rs` | `enum UserEvent` · `struct IpcRequest` · `struct IpcResponse` · `fn is_trusted_ipc_origin` · `fn send_ipc_error` · `fn apply_config_save` |
| `Windows/src/module_installer.rs` | `fn run_windows_tool` · `fn launch_windows_cmd` · `fn validate_external_url` · `fn open_url_windows` · `fn open_external_url` · `fn apps_list` |
| `Windows/src/owner.rs` | `fn is_owner_email` |
| `Windows/src/state.rs` | `fn lock_unpoisoned` · `fn atomic_write_bytes` · `fn validate_https_url` · `struct LocalConfig` · `struct DiskConfig` · `fn default_true` |
| `Windows/src/tokens.css` | Web / Windows WebView2 单一系统色彩总表（深浅双主题语义变量） |
| `Windows/src/ui.html` | Windows WebView2 前端界面模板（底栏只留静默更新与主题切换） |
| `Windows/src/updater.rs` | `fn semver_gt` · `fn cleanup_stale_old_binary` · `enum UpdateCheck` · `struct UpdatePlan` · `fn plan_update_from_catalog` · `fn check_and_apply_silent_updates` |

---

## 8. 单元测试与工程脚本清单

### A. Swift 单元测试（`Tests/**`）
| 测试文件 | 测试用例 |
| :--- | :--- |
| `Tests/JoshBoxAudienceTests/ToolAudienceTests.swift` | `testSignedOutSeesOnlyPublicTools` · `testOtherAccountSeesOnlyPublicTools` · `testOwnerSeesPublicAndOwnerToolsButNotRetired` · `testAudienceDefaultsAndUnknownValues` · `testRecommendedAppListsHaveNoRetiredOrUnknownAudience` |
| `Tests/JoshBoxCatalogTests/CatalogPayloadParityTests.swift` | `testMacPayloadEqualsGoldenFileByteForByte` · `testRealSamplesVerifyOnMac` · `testMacRejectsSignatureFromOtherContent` |
| `Tests/JoshBoxCatalogTests/MacHardeningTests.swift` | `testInstalledIndexWithDuplicateIDsKeepsFirstAndDoesNotCrash` · `testFrequentToolsWithDuplicateCatalogIDsKeepsFirstAndDoesNotCrash` · `testAppBundleNameAcceptsOrdinaryNames` · `testAppBundleNameRejectsUnsafeNames` · `testEveryToolInLiveCatalogSnapshotPassesAppBundleNameCheck` · `testInstallRefusesToolWithUnsafeAppBundleNameBeforeAnyIO` · `testLaunchRefusedWhenRecordHasUnsafeAppBundleName` · `testBrewPackageNameAcceptsOrdinaryNames` · `testBrewPackageNameRejectsUnsafeNames` · `testRecommendedAppWithUnsafeBrewNameIsFlagged` · `testEveryEntryInLiveAppsMacSnapshotPassesBrewCheck` |
| `Tests/OMBUsageMonitorTests/OMBUsageMonitorCoreTests.swift` | `testRootResolutionAndISO8601Parsing` · `testThreeTierAttributionAndHotRemap` · `testCrossTimezoneDayBoundaryAndCrossMonthScan` · `testTokensErrorFilterBadgesAndSorting` · `testIncrementalCursorPartialLineCorruptLineAndInodeReset` · `testUsageServiceLazyGatingAndMissingFilesTolerance` |

### B. 构建、签名与治理脚本（`Scripts/**`）
| 脚本路径 | 职责摘要 |
| :--- | :--- |
| `Scripts/archive_release.mjs` | 工程辅助脚本 |
| `Scripts/boundaries-baseline.json` | 工程辅助脚本 |
| `Scripts/boundaries.config.json` | 工程辅助脚本 |
| `Scripts/build_app.sh` | macOS 主壳 `JoshBox.app` + 子应用 `JOSH群聊消耗监控.app` Release 构建、代码签名与离线源打包 |
| `Scripts/build_windows.sh` | `cargo xwin` 交叉编译 Windows 64 位原生单文件 `JoshBox-Windows.exe` |
| `Scripts/catalog_pubkey.txt` | Ed25519 官方目录校验公钥（32B Hex，与主壳/Windows 壳冻结一致） |
| `Scripts/check-boundaries.mjs` | 工程辅助脚本 |
| `Scripts/check-consistency.mjs` | 工程辅助脚本 |
| `Scripts/check-hardcoded-colors.mjs` | 单一系统色彩总表静态门禁（全仓业务层零容忍硬编码色值，禁止历史预算回退） |
| `Scripts/clean-temp.mjs` | 外置 `JoshBox-TEMP` 软链自愈保护 + 清理 >7 天非活跃 worktree、日志与超期旧安装包 |
| `Scripts/compare-catalogs.mjs` | 工程辅助脚本 |
| `Scripts/gen-code-map.mjs` | 零依赖扫描全仓 Swift / Modules / SyncWorker / Windows 生成或校验 `docs/CODE_MAP.md` |
| `Scripts/generate_icon.swift` | CoreGraphics 矢量渲染 `AppIcon.icns` 原图 |
| `Scripts/install-git-hooks.mjs` | 安装跨机 `.git/hooks/pre-commit` 自动钩子（`npm prepare` 自动触发） |
| `Scripts/legacy-color-budgets.json` | 历史遗留兼容文件野生色值预算（已全部清零，禁止回退） |
| `Scripts/package_modules.sh` | 打包 `Modules/*` 为 ZIP、计算 SHA-256 并生成 Ed25519 `schemaVersion: 2` 签名目录（签名公钥必须等于客户端写死的那把，不等中止） |
| `Scripts/pre-commit-fast.mjs` | 提交前毫秒级自动刷新 `docs/CODE_MAP.md` 并执行 JS/JSON/Shell 语法速检 |
| `Scripts/release_joshlabs.sh` | Developer ID 签名、Apple 在线公证 (`notarytool` + `stapler`) 与同步至 `00JoshLabs` |
| `Scripts/sign_catalog.swift` | CryptoKit Ed25519 目录载荷签名工具（缺私钥直接报错，新建须显式 create-key 确认参数） |
| `Scripts/speed-check.mjs` | 工程辅助脚本 |
| `Scripts/test/guards.test.mjs` | 签名 / 打包公钥断言 / 清理模块保护的测试（临时 HOME 与沙盒，只用预览模式） |
| `Scripts/test/release-safety.test.mjs` | 工程辅助脚本 |
| `Scripts/verify.mjs` | 工程辅助脚本 |
| `Scripts/win-ui-click-test.mjs` | 工程辅助脚本 |
