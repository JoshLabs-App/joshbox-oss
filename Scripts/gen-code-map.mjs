#!/usr/bin/env node
/**
 * JoshBox 代码导航地图自动生成器（零第三方依赖）
 *
 * 自动扫描 Package.swift Targets、Sources/JoshBox/**、Sources/OMBUsageMonitor*、
 * Modules/**、SyncWorker/**、Windows/src/**、Tests/**、Scripts/**，提取 Swift / JS / Rust
 * 类型声明与 >600 行大文件内部视图/方法的符号名，生成 docs/CODE_MAP.md。
 *
 * 用法：
 *   npm run map                            # 秒级扫描全仓并刷新 docs/CODE_MAP.md
 *   node Scripts/gen-code-map.mjs --check  # CI / 门禁校验 docs/CODE_MAP.md 是否与源码同步
 */
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, posix, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');

const IGNORED_NAMES = new Set([
  '.git',
  '.build',
  'build',
  'dist',
  '.worktrees',
  'node_modules',
  '.wrangler',
  'target',
  '.DS_Store',
]);

function readLines(rel) {
  const full = resolve(root, rel);
  if (!existsSync(full)) return [];
  return readFileSync(full, 'utf8').replace(/\r\n/g, '\n').split('\n');
}

function countLines(rel) {
  const full = resolve(root, rel);
  if (!existsSync(full)) return 0;
  const raw = readFileSync(full, 'utf8').replace(/\r\n/g, '\n');
  if (raw.length === 0) return 0;
  const parts = raw.split('\n');
  return raw.endsWith('\n') ? parts.length - 1 : parts.length;
}

function walkFiles(dirRel, filterFn) {
  const absDir = resolve(root, dirRel);
  if (!existsSync(absDir)) return [];
  const results = [];
  const visit = (curAbs, curRel) => {
    const entries = readdirSync(curAbs, { withFileTypes: true }).sort((a, b) =>
      a.name.localeCompare(b.name),
    );
    for (const ent of entries) {
      if (IGNORED_NAMES.has(ent.name)) continue;
      if (ent.isSymbolicLink()) continue;
      const nextAbs = resolve(curAbs, ent.name);
      const nextRel = posix.join(curRel, ent.name);
      if (ent.isDirectory()) {
        visit(nextAbs, nextRel);
      } else if (ent.isFile() && (!filterFn || filterFn(nextRel, ent.name))) {
        results.push(nextRel);
      }
    }
  };
  visit(absDir, dirRel);
  return results.sort((a, b) => a.localeCompare(b));
}

function scanPackageTargets() {
  const lines = readLines('Package.swift');
  const rows = [];
  for (let i = 0; i < lines.length; i++) {
    const m = lines[i].match(/^\s*\.(executableTarget|target|testTarget)\s*\(/);
    if (!m) continue;
    const kind = m[1];
    const startLine = i + 1;
    let name = '';
    let targetPath = '';
    let deps = '-';
    for (let j = i + 1; j < Math.min(i + 12, lines.length); j++) {
      const nm = lines[j].match(/name:\s*"([^"]+)"/);
      if (nm) name = nm[1];
      const pm = lines[j].match(/path:\s*"([^"]+)"/);
      if (pm) targetPath = pm[1];
      const dm = lines[j].match(/dependencies:\s*\[([^\]]*)\]/);
      if (dm) {
        const parsed = [...dm[1].matchAll(/"([^"]+)"/g)].map((x) => `\`${x[1]}\``);
        if (parsed.length > 0) deps = parsed.join(', ');
      }
      if (/^\s*\)/.test(lines[j])) break;
    }
    if (name) {
      rows.push(`| \`${name}\` | \`${kind}\` | \`${targetPath}\` | ${deps} | \`Package.swift\` |`);
    }
  }
  return rows;
}

function extractSwiftTopSymbols(rel) {
  const lines = readLines(rel);
  const symbols = [];
  const declRe =
    /^(?:@\w+(?:\([^)]*\))?\s+)*(?:public\s+|internal\s+|private\s+|fileprivate\s+|final\s+)*(struct|class|enum|actor|protocol)\s+([A-Za-z_]\w*)/;
  for (let i = 0; i < lines.length; i++) {
    const m = lines[i].match(declRe);
    if (m) {
      symbols.push(`\`${m[1]} ${m[2]}\``);
    }
  }
  return symbols;
}

function scanSwiftTreeTable(dirRel) {
  const files = walkFiles(dirRel, (rel) => rel.endsWith('.swift'));
  return files.map((rel) => {
    const total = countLines(rel);
    const syms = extractSwiftTopSymbols(rel);
    const symCell = syms.length > 0 ? syms.join(' · ') : '入口脚本 (`@main` / AppKit 启动)';
    return `| \`${rel}\` | ${symCell} |`;
  });
}

function extractLargeFileAnchors(rel) {
  const lines = readLines(rel);
  const anchors = [];

  if (rel.endsWith('.swift')) {
    const markRe = /^\s*\/\/\s*MARK:\s*-?\s*(.+)$/;
    const typeRe =
      /^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*(?:public\s+|internal\s+|private\s+|fileprivate\s+|final\s+)*(struct|class|enum|actor|protocol)\s+([A-Za-z_]\w*)/;
    const funcRe =
      /^(\s{0,8})(?:@\w+(?:\([^)]*\))?\s+)*(?:public\s+|internal\s+|private\s+|fileprivate\s+|static\s+|override\s+)*func\s+([A-Za-z_]\w*)\s*\(/;
    const viewVarRe =
      /^(\s{0,8})(?:@\w+(?:\([^)]*\))?\s+)*(?:private\s+|internal\s+)?var\s+([A-Za-z_]\w*)\s*:\s*some\s+View\b/;

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const mm = line.match(markRe);
      if (mm) {
        anchors.push(`- **MARK: ${mm[1].trim()}**`);
        continue;
      }
      const tm = line.match(typeRe);
      if (tm && tm[1].length <= 4) {
        anchors.push(`- \`${tm[2]} ${tm[3]}\``);
        continue;
      }
      const vm = line.match(viewVarRe);
      if (vm) {
        anchors.push(`- \`var ${vm[2]}: some View\``);
        continue;
      }
      const fm = line.match(funcRe);
      if (fm && fm[2] !== 'encode' && fm[2] !== 'makeNSView' && fm[2] !== 'updateNSView') {
        anchors.push(`- \`func ${fm[2]}(...)\``);
      }
    }
  } else if (rel.endsWith('.js') || rel.endsWith('.mjs')) {
    const fnRe = /^(?:export\s+)?(?:async\s+)?function\s+([A-Za-z_]\w*)\s*\(/;
    const defaultExportRe = /^export\s+default\s*\{/;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const fm = line.match(fnRe);
      if (fm) {
        anchors.push(`- \`function ${fm[1]}(...)\``);
        continue;
      }
      if (defaultExportRe.test(line)) {
        anchors.push(`- \`export default { fetch(request, env, ctx) }\``);
        continue;
      }
      const routeM = line.match(/^\s*if\s*\(\s*path\s*===\s*"([^"]+)"(?:\s*&&\s*request\.method\s*===\s*"([A-Z]+)")?/);
      if (routeM) {
        anchors.push(`- 路由 \`${routeM[2] || 'ANY'} ${routeM[1]}\``);
        continue;
      }
      if (/^\s*if\s*\(\s*blobMatch\b/.test(line)) {
        anchors.push(`- 路由 \`GET /v1/clipboard/items/:id/blob\``);
      } else if (/^\s*if\s*\(\s*itemDeleteMatch\b/.test(line)) {
        anchors.push(`- 路由 \`DELETE /v1/clipboard/items/:id\``);
      } else if (/^\s*if\s*\(\s*favMatch\b.*PUT/.test(line)) {
        anchors.push(`- 路由 \`PUT|PATCH|POST /v1/clipboard/favorites/:id\``);
      } else if (/^\s*if\s*\(\s*favMatch\b.*DELETE/.test(line)) {
        anchors.push(`- 路由 \`DELETE /v1/clipboard/favorites/:id\``);
      }
    }
  } else if (rel.endsWith('.rs')) {
    const rsRe = /^(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?(struct|enum|fn)\s+([A-Za-z_]\w*)/;
    for (let i = 0; i < lines.length; i++) {
      const m = lines[i].match(rsRe);
      if (m) {
        anchors.push(`- \`${m[1]} ${m[2]}\``);
      }
    }
  }

  return anchors;
}

function scanLargeFiles(threshold = 600) {
  const roots = ['Sources', 'SyncWorker/src', 'Windows/src', 'Tests'];
  const large = [];
  for (const r of roots) {
    const files = walkFiles(r, (rel) => /\.(swift|js|mjs|rs)$/.test(rel));
    for (const rel of files) {
      const total = countLines(rel);
      if (total > threshold) {
        large.push({ rel, total });
      }
    }
  }
  large.sort((a, b) => b.total - a.total || a.rel.localeCompare(b.rel));
  return large.map(({ rel, total }) => {
    const anchors = extractLargeFileAnchors(rel);
    return `### \`${rel}\`\n${anchors.join('\n')}`;
  });
}

function scanModulesCatalog() {
  const modDir = resolve(root, 'Modules');
  if (!existsSync(modDir)) return [];
  const entries = readdirSync(modDir, { withFileTypes: true })
    .filter((e) => e.isDirectory() && !IGNORED_NAMES.has(e.name))
    .sort((a, b) => a.name.localeCompare(b.name));

  const rows = [];
  for (const ent of entries) {
    const manifestRel = posix.join('Modules', ent.name, 'tool.json');
    const manifestAbs = resolve(root, manifestRel);
    if (!existsSync(manifestAbs)) continue;
    const meta = JSON.parse(readFileSync(manifestAbs, 'utf8'));
    const subFiles = walkFiles(posix.join('Modules', ent.name))
      .map((f) => `\`${posix.basename(f)}\``)
      .join(' · ');
    const rt = meta.runtime || meta.kind || '-';
    rows.push(
      `| \`${meta.id}\` | ${meta.name} | \`${meta.kind}\` / \`${rt}\` | \`v${meta.version}\` | ${meta.category || '-'} | ${subFiles} |`,
    );
  }
  return rows;
}

function scanSyncWorkerRoutes() {
  const rel = 'SyncWorker/src/index.js';
  const lines = readLines(rel);
  const routes = [];
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const m = line.match(/^\s*if\s*\(\s*path\s*===\s*"([^"]+)"\s*&&\s*request\.method\s*===\s*"([A-Z]+)"/);
    if (m) {
      routes.push(`| \`${m[2]}\` | \`${m[1]}\` | \`${rel}\` |`);
      continue;
    }
    if (/^\s*if\s*\(\s*blobMatch\s*&&\s*request\.method\s*===\s*"GET"/.test(line)) {
      routes.push(`| \`GET\` | \`/v1/clipboard/items/:id/blob\` | \`${rel}\` |`);
    } else if (/^\s*if\s*\(\s*itemDeleteMatch\s*&&\s*request\.method\s*===\s*"DELETE"/.test(line)) {
      routes.push(`| \`DELETE\` | \`/v1/clipboard/items/:id\` | \`${rel}\` |`);
    } else if (/^\s*if\s*\(\s*favMatch\b.*PUT/.test(line)) {
      routes.push(`| \`PUT / PATCH / POST\` | \`/v1/clipboard/favorites/:id\` | \`${rel}\` |`);
    } else if (/^\s*if\s*\(\s*favMatch\s*&&\s*request\.method\s*===\s*"DELETE"/.test(line)) {
      routes.push(`| \`DELETE\` | \`/v1/clipboard/favorites/:id\` | \`${rel}\` |`);
    }
  }
  return routes;
}

function scanD1Tables(rel) {
  const lines = readLines(rel);
  const rows = [];
  for (let i = 0; i < lines.length; i++) {
    const m = lines[i].match(/^CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([A-Za-z_]\w*)\s*\(/i);
    if (!m) continue;
    const tableName = m[1];
    const startLine = i + 1;
    const cols = [];
    let pk = '-';
    for (let j = i + 1; j < lines.length; j++) {
      const raw = lines[j].trim();
      if (raw.startsWith(');')) break;
      const pkComposite = raw.match(/^PRIMARY\s+KEY\s*\(([^)]+)\)/i);
      if (pkComposite) {
        pk = `\`(${pkComposite[1]})\``;
        continue;
      }
      const colMatch = raw.match(/^([A-Za-z_]\w*)\s+([A-Z]+)/i);
      if (colMatch) {
        cols.push(`\`${colMatch[1]}\``);
        if (/PRIMARY\s+KEY/i.test(raw)) {
          pk = `\`${colMatch[1]}\``;
        }
      }
    }
    rows.push(`| \`${tableName}\` | \`${rel}\` | ${pk} | ${cols.join(', ')} |`);
  }
  return rows;
}

function scanWindowsShell() {
  const files = walkFiles('Windows/src');
  return files.map((rel) => {
    const total = countLines(rel);
    let summary = '';
    if (rel.endsWith('.rs')) {
      const anchors = extractLargeFileAnchors(rel)
        .slice(0, 6)
        .map((a) => a.replace(/^- /, ""));
      summary = anchors.join(' · ') || 'Rust 模块';
    } else if (rel.endsWith('ui.html')) {
      summary = 'Windows WebView2 前端界面模板（底栏只留静默更新与主题切换）';
    } else if (rel.endsWith('tokens.css')) {
      summary = 'Web / Windows WebView2 单一系统色彩总表（深浅双主题语义变量）';
    } else if (rel.endsWith('apps-win.json')) {
      summary = 'Windows 常用装机软件精选清单';
    } else {
      summary = 'Windows 资源文件';
    }
    return `| \`${rel}\` | ${summary} |`;
  });
}

function scanTestsTable() {
  const files = walkFiles('Tests', (rel) => rel.endsWith('.swift'));
  return files.map((rel) => {
    const total = countLines(rel);
    const lines = readLines(rel);
    const tests = [];
    for (let i = 0; i < lines.length; i++) {
      const m = lines[i].match(/^\s*func\s+(test[A-Za-z0-9_]+)\s*\(/);
      if (m) tests.push(`\`${m[1]}\``);
    }
    return `| \`${rel}\` | ${tests.join(' · ') || '-'} |`;
  });
}

function describeScript(rel) {
  const name = posix.basename(rel);
  const map = {
    'build_app.sh': 'macOS 主壳 `JoshBox.app` + 子应用 `JOSH群聊消耗监控.app` Release 构建、代码签名与离线源打包',
    'build_windows.sh': '`cargo xwin` 交叉编译 Windows 64 位原生单文件 `JoshBox-Windows.exe`',
    'catalog_pubkey.txt': 'Ed25519 官方目录校验公钥（32B Hex，与主壳/Windows 壳冻结一致）',
    'check-hardcoded-colors.mjs': '单一系统色彩总表静态门禁（全仓业务层零容忍硬编码色值，禁止历史预算回退）',
    'legacy-color-budgets.json': '历史遗留兼容文件野生色值预算（已全部清零，禁止回退）',
    'clean-temp.mjs': '外置 `JoshBox-TEMP` 软链自愈保护 + 清理 >7 天非活跃 worktree、日志与超期旧安装包',
    'gen-code-map.mjs': '零依赖扫描全仓 Swift / Modules / SyncWorker / Windows 生成或校验 `docs/CODE_MAP.md`',
    'generate_icon.swift': 'CoreGraphics 矢量渲染 `AppIcon.icns` 原图',
    'install-git-hooks.mjs': '安装跨机 `.git/hooks/pre-commit` 自动钩子（`npm prepare` 自动触发）',
    'package_modules.sh': '打包 `Modules/*` 为 ZIP、计算 SHA-256 并生成 Ed25519 `schemaVersion: 2` 签名目录（签名公钥必须等于客户端写死的那把，不等中止）',
    'pre-commit-fast.mjs': '提交前毫秒级自动刷新 `docs/CODE_MAP.md` 并执行 JS/JSON/Shell 语法速检',
    'release_joshlabs.sh': 'Developer ID 签名、Apple 在线公证 (`notarytool` + `stapler`) 与同步至 `00JoshLabs`',
    'sign_catalog.swift': 'CryptoKit Ed25519 目录载荷签名工具（缺私钥直接报错，新建须显式 create-key 确认参数）',
    'guards.test.mjs': '签名 / 打包公钥断言 / 清理模块保护的测试（临时 HOME 与沙盒，只用预览模式）',
  };
  return map[name] || '工程辅助脚本';
}

function scanScriptsTable() {
  const files = walkFiles('Scripts');
  return files.map((rel) => `| \`${rel}\` | ${describeScript(rel)} |`);
}

const packageTargets = scanPackageTargets();
const joshBoxSwiftRows = [
  ...scanSwiftTreeTable('Sources/JoshBox'),
  '| `Sources/JoshBox/apps-mac.json` | macOS 推荐装机软件清单正本（打包时复制进 dist 与 .app） |',
];
const ombCoreSwiftRows = scanSwiftTreeTable('Sources/OMBUsageMonitorCore');
const ombAppSwiftRows = scanSwiftTreeTable('Sources/OMBUsageMonitor');
const largeFileSections = scanLargeFiles(600);
const moduleRows = scanModulesCatalog();
const workerRoutes = scanSyncWorkerRoutes();
const d1Tables = scanD1Tables('SyncWorker/schema.sql');
const windowsRows = scanWindowsShell();
const testRows = scanTestsTable();
const scriptRows = scanScriptsTable();

const md = `# JoshBox 全局代码导航地图（自动生成）

> 由 \`Scripts/gen-code-map.mjs\` 自动扫描源码生成（运行 \`npm run map\` 毫秒级刷新；每次 \`git commit\` 由 \`pre-commit\` 钩子自动对齐；云端 CI 执行 \`node Scripts/gen-code-map.mjs --check\` 门禁）。
> **使用铁律**：改代码前先查本表定位文件与符号名，用 \`rg -n\` 搜符号后分段读取（本表不写行数 / 行号，避免每次编辑都产生改动），严禁盲目整读大文件。架构红线与拆巨石契约见 \`docs/ARCHITECTURE.md\`。

---

## 1. 核心业务域直达路由表

| 业务域 | 核心源码入口 | 关联服务 / 后端 / 模块 | 验证命令 |
| :--- | :--- | :--- | :--- |
| **macOS 原生主壳与响应式边栏** | \`Sources/JoshBox/JoshBoxApp.swift\`<br>\`Sources/JoshBox/Views/MainView.swift\`<br>\`Sources/JoshBox/Views/MainSidebarViews.swift\`<br>\`Sources/JoshBox/Views/MainCardsHomeView.swift\` | \`MainNavigationModels.swift\` · \`MainToolWorkspaceContainer.swift\` · \`MainBottomStatusBar.swift\` · \`FrequentToolsStore.swift\` · \`AppMetricsMonitor.swift\` | \`swift build\` |
| **模块商店 · Ed25519 验签 · 原子安装** | \`Sources/JoshBox/Services/ToolStore.swift\`<br>\`Sources/JoshBox/Models/ToolModels.swift\` | \`Scripts/package_modules.sh\` · \`Scripts/sign_catalog.swift\` · \`Modules/*/tool.json\` · \`HostAutoUpdater.swift\` | \`swift build\` |
| **跨端云剪贴板 & 多机状态同步** | \`Sources/JoshBox/Views/CloudClipboardView.swift\`<br>\`Sources/JoshBox/Views/AccountSyncSheet.swift\` | \`Sources/JoshBox/Services/CloudClipboardService.swift\` · \`SyncClient.swift\` · \`SyncWorker/src/index.js\` · \`SyncWorker/schema.sql\` | \`node --check SyncWorker/src/index.js\` |
| **JOSH群聊消耗监控（菜单栏子应用）** | \`Sources/OMBUsageMonitor/StatusBarController.swift\`<br>\`Sources/OMBUsageMonitor/UsagePopoverView.swift\`<br>\`Sources/OMBUsageMonitor/UsageViewModel.swift\` | \`Sources/OMBUsageMonitorCore/UsageStore.swift\` · \`UsageModels.swift\` · \`UsageService.swift\` · \`Modules/omb-usage-monitor/tool.json\` | \`swift test\` |
| **Windows WebView2 原生薄壳** | \`Windows/src/main.rs\`<br>\`Windows/src/api.rs\` | \`Windows/src/state.rs\` · \`Windows/src/updater.rs\` · \`Windows/src/ui.html\` · \`Scripts/build_windows.sh\` | \`./Scripts/build_windows.sh\` |
| **构建打包 · 目录瘦身 · 治理门禁** | \`Scripts/build_app.sh\`<br>\`Scripts/clean-temp.mjs\`<br>\`Scripts/gen-code-map.mjs\` | \`Scripts/pre-commit-fast.mjs\` · \`Scripts/install-git-hooks.mjs\` · \`.github/workflows/ci.yml\` | \`npm run map:check\`<br>\`npm run clean:temp\` |

---

## 2. SwiftPM Targets 全景表（\`Package.swift\`）

| Target 名称 | 类型 | 源码路径 | 依赖 | 定义文件 |
| :--- | :--- | :--- | :--- | :--- |
${packageTargets.join('\n')}

---

## 3. macOS Swift 源码文件与类型声明索引

### A. 主壳 \`Sources/JoshBox/**\`（共 ${joshBoxSwiftRows.length} 个文件）
| 文件路径 | 顶层类型声明 |
| :--- | :--- |
${joshBoxSwiftRows.join('\n')}

### B. 消耗监控内核 \`Sources/OMBUsageMonitorCore/**\`（共 ${ombCoreSwiftRows.length} 个文件）
| 文件路径 | 顶层类型声明 |
| :--- | :--- |
${ombCoreSwiftRows.join('\n')}

### C. 消耗监控菜单栏壳 \`Sources/OMBUsageMonitor/**\`（共 ${ombAppSwiftRows.length} 个文件）
| 文件路径 | 顶层类型声明 |
| :--- | :--- |
${ombAppSwiftRows.join('\n')}

---

## 4. >600 行大文件内部符号目录（用 \`rg -n\` 搜符号名定位）

${largeFileSections.join('\n\n')}

---

## 5. 功能模块目录（\`Modules/**\`，共 ${moduleRows.length} 个模块）

| 模块 ID | 名称 | Kind / Runtime | 版本 | 分类 | 模块内文件 |
| :--- | :--- | :--- | :--- | :--- | :--- |
${moduleRows.join('\n')}

---

## 6. SyncWorker 边缘同步路由与 D1 数据库表结构

### A. HTTP API 路由表（\`SyncWorker/src/index.js\`）
| 方法 | 路由路径 | 所在文件 |
| :--- | :--- | :--- |
${workerRoutes.join('\n')}

### B. D1 数据表结构（\`SyncWorker/schema.sql\`）
| 表名 | 定义文件 | 主键 (PK) | 列清单 |
| :--- | :--- | :--- | :--- |
${d1Tables.join('\n')}

---

## 7. Windows 原生薄壳（\`Windows/src/**\`）

| 文件路径 | 核心结构 / 职责 |
| :--- | :--- |
${windowsRows.join('\n')}

---

## 8. 单元测试与工程脚本清单

### A. Swift 单元测试（\`Tests/**\`）
| 测试文件 | 测试用例 |
| :--- | :--- |
${testRows.join('\n')}

### B. 构建、签名与治理脚本（\`Scripts/**\`）
| 脚本路径 | 职责摘要 |
| :--- | :--- |
${scriptRows.join('\n')}
`;

const outPath = resolve(root, 'docs/CODE_MAP.md');
if (process.argv.includes('--check')) {
  const cur = existsSync(outPath) ? readFileSync(outPath, 'utf8').replace(/\r\n/g, '\n') : '';
  if (cur !== md) {
    console.error('❌ docs/CODE_MAP.md 已过期，与当前源码不一致，请运行 npm run map 刷新！');
    process.exit(1);
  }
  console.log(`✅ docs/CODE_MAP.md 与最新源码 100% 同步`);
} else {
  mkdirSync(resolve(root, 'docs'), { recursive: true });
  writeFileSync(outPath, md, 'utf8');
  console.log(`✅ 已更新 docs/CODE_MAP.md`);
}
