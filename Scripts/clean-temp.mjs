#!/usr/bin/env node
/**
 * JoshBox 轻量临时文件自动清理脚本（规范：所有可再生重型编译/依赖缓存统一外置到 APP/TEMP/JoshBox-TEMP/）
 *
 * 原则：严守软链不断裂、增量编译缓存不误删，仅清理超期垃圾与临时日志：
 * - 保留：.build、Windows-target、node_modules、SyncWorker-node_modules、SyncWorker-.wrangler 及活跃 .app / catalog 签名包
 * - 清理：>7 天非活跃 .worktrees/*（跳过活跃 git worktree）、*.log、*.tmp、tmp-*、超期旧安装包（>7 天 *.dmg / *-notary.zip / 未被 catalog 引用的旧模块归档）
 *
 * 用法：
 *   node Scripts/clean-temp.mjs            # 默认清理超过 7 天的过期项与日志
 *   node Scripts/clean-temp.mjs --days=3   # 自定义过期天数
 *   node Scripts/clean-temp.mjs --dry-run  # 仅预览不删除
 */
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const ROOT = path.resolve(import.meta.dirname, '..');
const args = process.argv.slice(2);
const dryRun = args.includes('--dry-run');
const daysArg = args.find((a) => a.startsWith('--days='));
const parsedDays = daysArg ? Number(daysArg.slice('--days='.length)) : 7;
const MAX_AGE_DAYS = Number.isFinite(parsedDays) && parsedDays >= 0 ? parsedDays : 7;
const CUTOFF_MS = Date.now() - MAX_AGE_DAYS * 24 * 60 * 60 * 1000;

const removed = [];

// 项目内路径 → JoshBox-TEMP 下的子目录名（软链一律用绝对路径，项目再搬家也不失效）
const SYMLINK_MAP = {
  '.build': '.build',
  build: 'build',
  dist: 'dist',
  '.worktrees': '.worktrees',
  node_modules: 'node_modules',
  'Windows/target': 'Windows-target',
  'SyncWorker/.wrangler': 'SyncWorker-.wrangler',
  'SyncWorker/node_modules': 'SyncWorker-node_modules',
};

function safeRealpath(p) {
  try {
    return fs.realpathSync(p);
  } catch {
    return null;
  }
}

// TEMP 根：环境变量 JOSHBOX_TEMP_ROOT 优先；否则向上找名为 APP 的祖先目录下的 TEMP；都没有退回 ~/Desktop/APP/TEMP
function resolveTempRoot() {
  if (process.env.JOSHBOX_TEMP_ROOT) return path.resolve(process.env.JOSHBOX_TEMP_ROOT);
  let dir = ROOT;
  while (path.dirname(dir) !== dir) {
    dir = path.dirname(dir);
    if (path.basename(dir) === 'APP') return path.join(dir, 'TEMP', 'JoshBox-TEMP');
  }
  return path.join(os.homedir(), 'Desktop', 'APP', 'TEMP', 'JoshBox-TEMP');
}
const TEMP_ROOT = resolveTempRoot();
const relinked = [];

// 0. 软链自愈：目标目录缺失就补建；软链失效、指错或缺失就按 TEMP 真实位置重建（只动软链，不动实体目录）
for (const [rel, sub] of Object.entries(SYMLINK_MAP)) {
  const linkAbs = path.join(ROOT, rel);
  const target = path.join(TEMP_ROOT, sub);
  if (!fs.existsSync(path.dirname(linkAbs))) continue;
  let lst = null;
  try {
    lst = fs.lstatSync(linkAbs);
  } catch {
    // 不存在，下面新建
  }
  if (lst && !lst.isSymbolicLink()) continue; // 实体目录不碰，避免误删
  const current = lst ? fs.readlinkSync(linkAbs) : null;
  if (current === target && fs.existsSync(target)) continue;
  if (dryRun) {
    relinked.push(`[dry-run] ${rel} -> ${target}`);
    continue;
  }
  try {
    fs.mkdirSync(target, { recursive: true });
    if (current !== target) {
      if (lst) fs.unlinkSync(linkAbs);
      fs.symlinkSync(target, linkAbs);
    }
    relinked.push(`${rel} -> ${target}`);
  } catch (err) {
    console.warn(`clean-temp: 软链自愈失败 ${rel}: ${err.message}`);
  }
}
if (relinked.length > 0) console.log(`clean-temp: 软链自愈 ${relinked.length} 项: ${relinked.join(', ')}`);

function getActiveWorktreePaths() {
  const active = new Set();
  try {
    const out = execFileSync('git', ['worktree', 'list', '--porcelain'], {
      cwd: ROOT,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    });
    let currentPath = null;
    let isPrunable = false;
    const flush = () => {
      if (currentPath && !isPrunable) {
        const real = safeRealpath(currentPath);
        active.add(path.resolve(currentPath));
        if (real) active.add(real);
      }
      currentPath = null;
      isPrunable = false;
    };
    for (const line of out.split('\n')) {
      if (line.startsWith('worktree ')) {
        flush();
        currentPath = line.slice('worktree '.length).trim();
      } else if (line.startsWith('prunable')) {
        isPrunable = true;
      } else if (line.trim() === '') {
        flush();
      }
    }
    flush();
  } catch {
    // 非 git 仓库或 git 不可用时跳过
  }
  return active;
}

function removeTarget(targetPath, label) {
  try {
    const lst = fs.lstatSync(targetPath);
    if (lst.isSymbolicLink()) {
      // 严禁删除任何符号链接本身
      return;
    }
  } catch {
    return;
  }
  if (dryRun) {
    removed.push(`[dry-run] ${label}`);
    return;
  }
  try {
    fs.rmSync(targetPath, { recursive: true, force: true });
    removed.push(label);
  } catch {
    // 清理脚本永不阻断正常构建
  }
}

// 1. 清理已失效的 git worktree 元数据，并删除超过 MAX_AGE_DAYS 天的非活跃 .worktrees 子目录
try {
  if (!dryRun) {
    execFileSync('git', ['worktree', 'prune'], { cwd: ROOT, stdio: 'ignore' });
  }
} catch {
  // ignore
}

const worktreesDir = safeRealpath(path.join(ROOT, '.worktrees'));
if (worktreesDir && fs.existsSync(worktreesDir)) {
  const activeWorktrees = getActiveWorktreePaths();
  for (const ent of fs.readdirSync(worktreesDir, { withFileTypes: true })) {
    if (ent.name === '.DS_Store') continue;
    const full = path.join(worktreesDir, ent.name);
    const linked = path.join(ROOT, '.worktrees', ent.name);
    if (activeWorktrees.has(full) || activeWorktrees.has(linked)) continue;
    try {
      const stat = fs.lstatSync(full);
      if (stat.mtimeMs < CUTOFF_MS) {
        removeTarget(full, `.worktrees/${ent.name}`);
      }
    } catch {
      // ignore
    }
  }
}

// 2. 清理项目目录与 JoshBox-TEMP 根目录下的临时日志与 *.tmp（严守增量缓存不删）
const scanDirs = new Set([
  ROOT,
  path.join(ROOT, 'SyncWorker'),
  path.join(ROOT, 'Windows'),
]);
if (fs.existsSync(TEMP_ROOT)) scanDirs.add(TEMP_ROOT);

const TEMP_FILE_RE = /^(?:npm-debug\.log.*|yarn-debug\.log.*|pnpm-debug\.log.*|tmp-.*|joshbox-(?:icon|release|prev-pkg)\..*|.*\.(?:log|tmp))$/i;
const KEEP_NAMES = new Set([
  '.build',
  'build',
  'dist',
  '.worktrees',
  'node_modules',
  'Windows-target',
  'SyncWorker-.wrangler',
  'SyncWorker-node_modules',
  '.wrangler',
  'target',
]);

for (const dir of scanDirs) {
  if (!fs.existsSync(dir)) continue;
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (KEEP_NAMES.has(ent.name) || ent.isSymbolicLink()) continue;
    if (TEMP_FILE_RE.test(ent.name)) {
      const full = path.join(dir, ent.name);
      const relLabel = path.relative(ROOT, full);
      removeTarget(full, relLabel.startsWith('..') ? `TEMP/${ent.name}` : relLabel);
    }
  }
}

// 3. 清理 build/ 下超期的旧安装包（*.dmg / *.pkg / *-notary.zip），保留当前 .app 与自更新归档
const buildOutDir = safeRealpath(path.join(ROOT, 'build'));
if (buildOutDir && fs.existsSync(buildOutDir)) {
  for (const ent of fs.readdirSync(buildOutDir, { withFileTypes: true })) {
    if (ent.isSymbolicLink()) continue;
    if (/\.(?:dmg|pkg)$/i.test(ent.name) || /-notary\.zip$/i.test(ent.name)) {
      const full = path.join(buildOutDir, ent.name);
      try {
        const stat = fs.lstatSync(full);
        if (stat.mtimeMs < CUTOFF_MS) {
          removeTarget(full, `build/${ent.name}`);
        }
      } catch {
        // ignore
      }
    }
  }
}

// 4. 清理 dist/packages/ 下未被当前 dist/catalog.json 引用且超过 MAX_AGE_DAYS 天的历史旧版模块归档
const distOutDir = safeRealpath(path.join(ROOT, 'dist'));
if (distOutDir && fs.existsSync(distOutDir)) {
  const referencedZips = new Set();
  const catalogPath = path.join(distOutDir, 'catalog.json');
  if (fs.existsSync(catalogPath)) {
    try {
      const catalog = JSON.parse(fs.readFileSync(catalogPath, 'utf8'));
      for (const tool of catalog.tools || []) {
        if (typeof tool.downloadURL === 'string') {
          referencedZips.add(path.basename(tool.downloadURL));
        }
      }
    } catch {
      // catalog 解析异常时不误删任何归档
      referencedZips.add('*');
    }
  }

  const pkgDir = path.join(distOutDir, 'packages');
  if (!referencedZips.has('*') && referencedZips.size > 0 && fs.existsSync(pkgDir)) {
    for (const ent of fs.readdirSync(pkgDir, { withFileTypes: true })) {
      if (ent.isSymbolicLink() || !ent.name.endsWith('.zip')) continue;
      if (referencedZips.has(ent.name)) continue;
      const full = path.join(pkgDir, ent.name);
      try {
        const stat = fs.lstatSync(full);
        if (stat.mtimeMs < CUTOFF_MS) {
          removeTarget(full, `dist/packages/${ent.name}`);
        }
      } catch {
        // ignore
      }
    }
  }
}

if (removed.length > 0) {
  console.log(`🧹 clean-temp: cleaned ${removed.length} item(s): ${removed.join(', ')}`);
} else {
  console.log(`🧹 clean-temp: clean (0 expired items, threshold ${MAX_AGE_DAYS}d)`);
}
