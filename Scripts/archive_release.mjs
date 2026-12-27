#!/usr/bin/env node
/**
 * 发布归档：把线上现行的一整套产物下载下来，按版本号存成一份，旁边写清单（文件名、字节数、SHA-256）。
 * 独立脚本，不接进发布脚本；发版前手动跑一次，就有了「上一版」可以换回去（回滚步骤见 docs/RELEASE_ARCHIVE.md）。
 *
 * 存的内容：catalog.json、apps-mac.json、apps-win.json、DMG、Mac 静默更新包、Windows 包、目录里每个模块包。
 * 线上文件一律当不可信数据：只下载、只算指纹，不执行、不解压；只下载与 --base 同域名同端口的地址。
 * 核对：Mac 包 / Windows 包 / 模块包的指纹必须与线上目录里写的一致，不一致就非零退出（文件仍保留，清单里标「不一致」）。
 *
 * 用法：node Scripts/archive_release.mjs [--base https://joshlabs.app/joshbox] [--out <归档根目录>]
 * 默认 --out：JoshBox 主检出（git worktree 列表里的主工作区）上一级目录下的「JoshBox-发布归档」；查不到就用 ~/Desktop/JoshBox-发布归档。
 * 目标版本目录已存在就拒绝覆盖。
 */
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readdirSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const args = process.argv.slice(2);
const opt = (n) => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : null; };
const base = (opt('--base') || 'https://joshlabs.app/joshbox').replace(/\/+$/, '');
const baseOrigin = new URL(base).origin;
const here = dirname(fileURLToPath(import.meta.url));

function defaultOut() {
  try {
    const out = execFileSync('git', ['-C', join(here, '..'), 'worktree', 'list', '--porcelain'], { encoding: 'utf8' });
    const main = out.split('\n').find((l) => l.startsWith('worktree '))?.slice(9).trim();
    if (main && existsSync(main)) return join(dirname(main), 'JoshBox-发布归档');
  } catch { /* 查不到就用兜底 */ }
  return join(homedir(), 'Desktop', 'JoshBox-发布归档');
}
const outRoot = resolve(opt('--out') || defaultOut());

function fail(msg) { console.error(`错误：${msg}`); process.exit(1); }

async function get(url) {
  const res = await fetch(url, { headers: { 'User-Agent': 'JoshBox-archiver/1.0' }, redirect: 'error' });
  if (!res.ok) throw new Error(`下载失败 ${url}：HTTP ${res.status}`);
  return Buffer.from(await res.arrayBuffer());
}
const sha256 = (b) => createHash('sha256').update(b).digest('hex');

// 目录里的下载地址不可信：必须与 base 同源，文件名只取最后一段且不含路径跳转
function checkedUrl(raw, what) {
  let u;
  try { u = new URL(raw); } catch { fail(`${what} 的下载地址不是有效网址：${raw}`); }
  if (u.origin !== baseOrigin) fail(`${what} 的下载地址不在 ${baseOrigin} 内，拒绝下载：${raw}`);
  const name = basename(u.pathname);
  if (!name || name === '.' || name === '..' || /[\\/\0]/.test(name)) fail(`${what} 的文件名不合法：${raw}`);
  return { url: u.href, name };
}

const catalogBytes = await get(`${base}/catalog.json`).catch((e) => fail(e.message));
let catalog;
try { catalog = JSON.parse(catalogBytes.toString('utf8')); } catch { fail('线上 catalog.json 不是有效 JSON'); }
const host = catalog.latestHost || {};
const version = String(host.version || '');
if (!/^\d+\.\d+\.\d+([-.][0-9A-Za-z.]+)?$/.test(version)) fail(`线上目录里的版本号读不出来或格式不对：${JSON.stringify(host.version)}`);

const dir = join(outRoot, version);
if (existsSync(dir) && readdirSync(dir).length > 0) fail(`版本目录已存在且非空，拒绝覆盖：${dir}`);
mkdirSync(join(dir, 'packages'), { recursive: true });

// 要存的东西：[相对路径, 网址, 线上目录里写的指纹或 null, 说明]
const jobs = [
  ['catalog.json', `${base}/catalog.json`, null, '线上目录'],
  ['apps-mac.json', `${base}/apps-mac.json`, null, 'Mac 推荐应用清单'],
  ['apps-win.json', `${base}/apps-win.json`, null, 'Windows 推荐应用清单'],
];
if (host.macDownloadURL) { const { url, name } = checkedUrl(host.macDownloadURL, 'Mac DMG'); jobs.push([name, url, null, 'Mac DMG']); }
if (host.macAppZipURL) { const { url, name } = checkedUrl(host.macAppZipURL, 'Mac 静默更新包'); jobs.push([name, url, host.macSha256 || null, 'Mac 静默更新包']); }
if (host.winDownloadURL) { const { url, name } = checkedUrl(host.winDownloadURL, 'Windows 包'); jobs.push([name, url, host.winSha256 || null, 'Windows 包']); }
for (const t of catalog.tools || []) {
  const { url, name } = checkedUrl(t.downloadURL, `模块 ${t.id}`);
  jobs.push([`packages/${name}`, url, t.sha256 || null, `模块 ${t.id} ${t.version}`]);
}

const rows = [];
let mismatch = 0;
for (const [rel, url, expected, note] of jobs) {
  let data;
  try { data = await get(url); } catch (e) { fail(`${note}：${e.message}（已下载的文件留在 ${dir}，清单未写）`); }
  const actual = sha256(data);
  writeFileSync(join(dir, rel), data); // 只存，不执行、不解压
  let status = '无线上指纹可核对';
  if (expected) {
    if (expected.toLowerCase() === actual) status = '与线上目录一致';
    else { status = `不一致（线上目录写的是 ${expected}）`; mismatch += 1; }
  }
  rows.push({ rel, bytes: data.length, actual, status, note });
  console.log(`  ${status.startsWith('不一致') ? '[不一致]' : '[ok]'} ${rel}  ${data.length} 字节  ${actual.slice(0, 12)}…  ${status}`);
}

const total = rows.reduce((a, r) => a + r.bytes, 0);
const lines = [
  `JoshBox 发布归档清单  版本 ${version}`,
  `来源：${base}  归档时间：${new Date().toISOString()}`,
  `文件数：${rows.length}（不含本清单）  总字节数：${total}`,
  `指纹核对：${mismatch === 0 ? '全部与线上目录一致' : `${mismatch} 个不一致，见下`}`,
  '',
  'SHA-256\t字节数\t文件名\t说明\t核对',
  ...rows.map((r) => `${r.actual}\t${r.bytes}\t${r.rel}\t${r.note}\t${r.status}`),
  '',
];
writeFileSync(join(dir, '清单.txt'), lines.join('\n'));
console.log(`\n归档目录：${dir}\n文件 ${rows.length} 个，总 ${total} 字节；清单：${join(dir, '清单.txt')}`);
if (mismatch) fail(`${mismatch} 个文件的指纹与线上目录里写的不一致（见清单）。`);
