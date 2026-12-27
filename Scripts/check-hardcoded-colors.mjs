#!/usr/bin/env node
/**
 * JoshBox 单一系统色彩总表 · 业务层零野生色值硬门禁（JOSHUA 2026-11-23）
 *
 * 规则：
 * 1. 全项目系统配色唯一真源：
 *    - macOS SwiftUI：`Sources/JoshBox/Models/AppTheme.swift`（JoshBoxPalette + ThemePalette）
 *    - Web / Windows WebView2：`Windows/src/tokens.css`
 * 2. 业务视图与前端模板严禁私自硬编码 `Color(red:...)` / `Color(hex:...)` / `#hex` / `rgb()` / `hsl()` / `var(--x, #...)`。
 * 3. 全项目非豁免文件 0 容忍；历史遗留预算（`Scripts/legacy-color-budgets.json`）已全部清零，严禁以任何方式回退或重新放宽。
 */
import { existsSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { performance } from 'node:perf_hooks';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const budgetPath = resolve(root, 'Scripts/legacy-color-budgets.json');
const scanRoots = ['Sources', 'Windows/src', 'Modules', 'SyncWorker/src'];

// 单一系统色彩总表真源文件显式豁免
const EXEMPT_FILES = new Set([
  'Sources/JoshBox/Models/AppTheme.swift',
  'Windows/src/tokens.css',
  'SyncWorker/src/email-tokens.js', // 登录邮件 / 确认页读不到 tokens.css
]);

const IGNORED_DIRS = new Set(['node_modules', 'target', '.git', '.build', 'build', 'dist', '.wrangler']);

const WEB_COLOR_RE = /(?<!&)#[0-9a-fA-F]{3,8}\b|\brgba?\([^)\n]+\)|\bhsla?\([^)\n]+\)/g;
const SWIFT_COLOR_RE =
  /\b(?:Color|NSColor)\s*\(\s*(?:red|hue|white|hex|srgbRed|calibratedRed|deviceRed)\s*:|(?<!&)#[0-9a-fA-F]{6,8}\b/g;

function walk(dir, out = []) {
  if (!existsSync(dir)) return out;
  for (const name of readdirSync(dir)) {
    if (IGNORED_DIRS.has(name)) continue;
    const full = join(dir, name);
    const st = statSync(full);
    if (st.isDirectory()) {
      walk(full, out);
    } else if (/\.(swift|css|html|js|mjs|ts|tsx)$/.test(name)) {
      out.push(full);
    }
  }
  return out;
}

function countWildColors(filePath) {
  const isSwift = filePath.endsWith('.swift');
  const re = isSwift ? SWIFT_COLOR_RE : WEB_COLOR_RE;
  const src = readFileSync(filePath, 'utf8');
  let count = 0;

  for (const rawLine of src.split('\n')) {
    const line = rawLine.trim();
    if (!line || line.startsWith('//') || line.startsWith('*') || line.startsWith('/*') || line.startsWith('<!--')) {
      continue;
    }
    const stripped = line
      .replace(/\/\*.*?\*\//g, '')
      .replace(/<!--.*?-->/g, '')
      .replace(/(^|\s)\/\/.*$/, '$1');
    const matches = stripped.match(re);
    if (matches) count += matches.length;
  }
  return count;
}

const t0 = performance.now();
const files = scanRoots.flatMap((r) => walk(resolve(root, r)));
const counts = {};
let scanned = 0;

for (const abs of files) {
  const rel = relative(root, abs).replaceAll('\\', '/');
  if (EXEMPT_FILES.has(rel)) continue;
  scanned += 1;
  const n = countWildColors(abs);
  if (n > 0) counts[rel] = n;
}

if (process.argv.includes('--update-budgets')) {
  if (Object.keys(counts).length > 0) {
    console.error(
      '❌ [禁止回退] 历史硬编码色值预算已全部清零，禁止通过 --update-budgets 重新写入非零预算：' +
        Object.keys(counts).join(', '),
    );
    process.exit(1);
  }
  writeFileSync(budgetPath, '{}\n', 'utf8');
  console.log('✅ 历史野生色值预算保持清零（0 文件 / 0 处）');
  process.exit(0);
}

const budgets = existsSync(budgetPath) ? JSON.parse(readFileSync(budgetPath, 'utf8')) : {};
const violations = [];

for (const [rel, max] of Object.entries(budgets)) {
  if (Number(max) > 0) {
    violations.push(
      `  - [禁止回退] ${budgetPath.split('/').slice(-2).join('/')} 中 ${rel} 设为 ${max}；存量色值预算已全部清零，严禁重新放宽`,
    );
  }
}

for (const [rel, n] of Object.entries(counts)) {
  const hint = rel.endsWith('.swift')
    ? 'Sources/JoshBox/Models/AppTheme.swift'
    : 'Windows/src/tokens.css (var(--...))';
  violations.push(
    `  - [禁止野生色值] ${rel} 含 ${n} 处硬编码色值，请改用单一色彩总表 ${hint}`,
  );
}

if (violations.length > 0) {
  console.error('❌ JoshBox 业务层零野生色值门禁未通过：\n' + violations.join('\n'));
  process.exit(1);
}

const ms = (performance.now() - t0).toFixed(1);
console.log(
  `✅ 业务层零野生色值门禁通过（扫描 ${scanned} 个文件 · 全仓业务层 0 野生色值 · 历史冻结预算已清零，耗时 ${ms}ms）`,
);
