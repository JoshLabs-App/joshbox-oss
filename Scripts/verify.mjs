#!/usr/bin/env node
/**
 * 发版总门禁：把仓库里所有测试串起来跑，一项失败整体就非零退出，并点名是哪一项。
 * 串行、全部 nice -n 10（这台机器很忙，不并行）；某一项失败后其余项照跑，最后统一汇总。
 *
 * 步骤：一致性检查 → Node 全部 *.test.mjs → cargo test（Windows）→ swift test（Mac）
 * 用法：
 *   node Scripts/verify.mjs                 # 全部
 *   node Scripts/verify.mjs --list          # 只列出要跑什么，不执行
 *   node Scripts/verify.mjs --only node     # 只跑某一项：consistency | node | cargo | swift
 *   node Scripts/verify.mjs --root <dir>    # 指向别的源码树（测试用）
 * Node 测试文件自动发现，新增的测试文件不用再登记。
 */
import { spawnSync } from 'node:child_process';
import { existsSync, readdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const args = process.argv.slice(2);
const opt = (name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : null; };
const selfRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const root = resolve(opt('--root') || selfRoot);
const only = opt('--only');
const listOnly = args.includes('--list');

const SKIP = new Set(['node_modules', '.git', '.build', 'build', 'dist', 'target', '.worktrees', '.swiftpm']);
function findTests(dir, out = []) {
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    if (SKIP.has(e.name)) continue;
    const p = join(dir, e.name);
    if (e.isDirectory()) findTests(p, out);
    else if (e.name.endsWith('.test.mjs')) out.push(relative(root, p).split('\\').join('/'));
  }
  return out;
}
const nodeTests = findTests(root).sort();

const steps = [
  { key: 'consistency', label: '一致性检查（版本号 / 公钥 / 主人哈希）', cwd: root, cmd: ['nice', '-n', '10', 'node', join(selfRoot, 'Scripts', 'check-consistency.mjs'), root] },
  { key: 'node', label: `Node 测试（${nodeTests.length} 个文件）`, cwd: root, cmd: ['nice', '-n', '10', 'node', '--test', ...nodeTests] },
  { key: 'cargo', label: 'Rust 测试（Windows 端 cargo test）', cwd: join(root, 'Windows'), cmd: ['nice', '-n', '10', 'cargo', 'test'] },
  { key: 'swift', label: 'Swift 测试（Mac 端 swift test）', cwd: root, cmd: ['nice', '-n', '10', 'swift', 'test'] },
].filter((s) => !only || s.key === only);

if (only && steps.length === 0) {
  console.error(`未知的 --only 取值：${only}（可选 consistency | node | cargo | swift）`);
  process.exit(2);
}

if (listOnly) {
  for (const s of steps) console.log(`[${s.key}] ${s.label}\n    ${s.cmd.join(' ')}`);
  process.exit(0);
}

const env = { ...process.env, PATH: `${join(homedir(), '.cargo', 'bin')}:${process.env.PATH}` };
const results = [];
for (const [i, s] of steps.entries()) {
  console.log(`\n==> [${i + 1}/${steps.length}] ${s.label}`);
  if (s.key === 'cargo' && !existsSync(join(s.cwd, 'Cargo.toml'))) {
    console.error('    找不到 Windows/Cargo.toml');
    results.push({ s, ok: false, code: 'missing' });
    continue;
  }
  const t0 = Date.now();
  const r = spawnSync(s.cmd[0], s.cmd.slice(1), { cwd: s.cwd, stdio: 'inherit', env });
  const ok = r.status === 0;
  results.push({ s, ok, code: r.error ? String(r.error.message) : r.status, sec: Math.round((Date.now() - t0) / 1000) });
}

console.log('\n==> 汇总');
for (const { s, ok, code, sec } of results) {
  console.log(`  ${ok ? '通过' : '失败'}  ${s.label}${sec != null ? `  ${sec} 秒` : ''}${ok ? '' : `  （退出码 ${code}）`}`);
}
const failed = results.filter((r) => !r.ok);
if (failed.length) {
  console.error(`\nverify 失败：${failed.length} 项未通过 —— ${failed.map((f) => f.s.label).join('；')}`);
  process.exit(1);
}
console.log(`\nverify 通过：${results.length} 项全部通过。`);
