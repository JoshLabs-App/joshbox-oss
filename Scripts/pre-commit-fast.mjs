#!/usr/bin/env node
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { performance } from 'node:perf_hooks';
import { fileURLToPath } from 'node:url';

const t0 = performance.now();
const rootDir = resolve(dirname(fileURLToPath(import.meta.url)), '..');

const stagedRaw = execFileSync(
  'git',
  ['diff', '--cached', '--name-only', '--diff-filter=ACMR'],
  { cwd: rootDir, encoding: 'utf8' },
);
const stagedFiles = stagedRaw
  .split(/\r?\n/)
  .map((s) => s.trim())
  .filter(Boolean);

if (stagedFiles.length === 0) {
  process.exit(0);
}

// 1. 单一系统色彩总表 · 零硬编码色彩门禁（毫秒级）
const colorRes = spawnSync(process.execPath, [resolve(rootDir, 'Scripts/check-hardcoded-colors.mjs')], {
  cwd: rootDir,
  stdio: 'inherit',
});
if ((colorRes.status ?? 1) !== 0) {
  process.exit(colorRes.status ?? 1);
}

// 1b. 模块边界 + 单文件 ≤800 行门禁（AI 友好架构，D-267）
const bRes = spawnSync(process.execPath, [resolve(rootDir, 'Scripts/check-boundaries.mjs')], { cwd: rootDir, stdio: 'inherit' });
if ((bRes.status ?? 1) !== 0) {
  process.exit(bRes.status ?? 1);
}

// 2. 自动刷新代码导航地图（毫秒级），保证 docs/CODE_MAP.md 与本次提交源码 100% 同步对齐
const mapRes = spawnSync(process.execPath, [resolve(rootDir, 'Scripts/gen-code-map.mjs')], {
  cwd: rootDir,
  stdio: 'inherit',
});
if ((mapRes.status ?? 1) !== 0) {
  process.exit(mapRes.status ?? 1);
}
if (existsSync(resolve(rootDir, 'docs/CODE_MAP.md'))) {
  execFileSync('git', ['add', '--', 'docs/CODE_MAP.md'], { cwd: rootDir });
}

// 3. 暂存 JS/MJS/JSON/Shell 语法速检
const jsFiles = stagedFiles.filter(
  (rel) => /\.(js|mjs)$/.test(rel) && existsSync(resolve(rootDir, rel)),
);
const jsonFiles = stagedFiles.filter(
  (rel) => /\.json$/.test(rel) && existsSync(resolve(rootDir, rel)),
);
const shFiles = stagedFiles.filter(
  (rel) => /\.sh$/.test(rel) && existsSync(resolve(rootDir, rel)),
);

const syntaxErrors = [];

for (const rel of jsFiles) {
  const chk = spawnSync(process.execPath, ['--check', resolve(rootDir, rel)], {
    cwd: rootDir,
    encoding: 'utf8',
  });
  if ((chk.status ?? 1) !== 0) {
    syntaxErrors.push(`${rel} - ${(chk.stderr || chk.stdout || 'JS syntax error').trim()}`);
  }
}

for (const rel of jsonFiles) {
  try {
    JSON.parse(readFileSync(resolve(rootDir, rel), 'utf8'));
  } catch (err) {
    syntaxErrors.push(`${rel} - JSON parse error: ${err?.message ?? String(err)}`);
  }
}

for (const rel of shFiles) {
  const abs = resolve(rootDir, rel);
  const firstLine = readFileSync(abs, 'utf8').split(/\r?\n/, 1)[0] || '';
  const shellBin = firstLine.includes('zsh') ? '/bin/zsh' : '/bin/bash';
  const chk = spawnSync(shellBin, ['-n', abs], {
    cwd: rootDir,
    encoding: 'utf8',
  });
  if ((chk.status ?? 1) !== 0) {
    syntaxErrors.push(`${rel} - ${(chk.stderr || chk.stdout || 'Shell syntax error').trim()}`);
  }
}

if (syntaxErrors.length > 0) {
  console.error('❌ [pre-commit] 暂存文件存在语法错误，已拦截提交：');
  for (const msg of syntaxErrors) {
    console.error(`  ${msg}`);
  }
  process.exit(1);
}

const elapsedMs = Math.round(performance.now() - t0);
console.log(
  `✅ [pre-commit] 色彩门禁、代码地图对齐与语法速检通过 (暂存 ${stagedFiles.length} 个文件，耗时 ${elapsedMs}ms)`,
);
