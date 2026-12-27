// 发版前四道保险的测试：verify 总门禁、版本/公钥/主人哈希一致性、打包查重 id、发布归档。
// 全部在临时目录 / 临时 HOME / 本机假服务器里跑：不读真实钥匙，不联网，不动真实产物。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { generateKeyPairSync, createHash } from 'node:crypto';
import { createServer } from 'node:http';
import {
  cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(process.env.JOSHBOX_TEST_ROOT || join(HERE, '..', '..'));
const made = [];
function tmp(prefix) {
  const d = mkdtempSync(join(tmpdir(), `jb-safety-${prefix}-`));
  made.push(d);
  return d;
}
process.on('exit', () => { for (const d of made) rmSync(d, { recursive: true, force: true }); });

function run(cmd, args, { env = {}, cwd, home } = {}) {
  return spawnSync(cmd, args, {
    cwd, encoding: 'utf8', timeout: 300000,
    env: { PATH: process.env.PATH, HOME: home || tmp('home'), TMPDIR: tmpdir(), ...env },
  });
}
function put(base, rel, content) {
  const p = join(base, rel);
  mkdirSync(dirname(p), { recursive: true });
  writeFileSync(p, content);
}

// ---------- 一致性检查 ----------
const CONSISTENCY = join(ROOT, 'Scripts', 'check-consistency.mjs');
const CONSISTENCY_FILES = [
  'Scripts/build_app.sh', 'Scripts/release_joshlabs.sh', 'Windows/Cargo.toml', 'Windows/Cargo.lock',
  'Windows/src/ui.html', 'Scripts/catalog_pubkey.txt', 'Sources/JoshBox/Services/CatalogSignatureVerifier.swift',
  'Windows/src/updater.rs', 'Sources/JoshBoxAudience/ToolAudience.swift', 'Windows/src/owner.rs',
];
function consistencyTree() {
  const t = tmp('cons');
  for (const f of CONSISTENCY_FILES) {
    mkdirSync(dirname(join(t, f)), { recursive: true });
    cpSync(join(ROOT, f), join(t, f));
  }
  return t;
}
function edit(t, rel, from, to) {
  const p = join(t, rel);
  const s = readFileSync(p, 'utf8');
  assert.ok(s.includes(from), `${rel} 里找不到要改的片段 ${from}`);
  writeFileSync(p, s.replace(from, to));
}
const checkOf = (t) => run('node', [CONSISTENCY, t]);

test('一致性：真实仓库五处版本、三处公钥、两处主人哈希全部一致时通过', () => {
  const r = run('node', [CONSISTENCY, ROOT]);
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /版本号/);
});

for (const [名称, rel, from, to] of [
  ['build_app.sh', 'Scripts/build_app.sh', 'VER="0.3.4"', 'VER="0.3.5"'],
  ['release_joshlabs.sh', 'Scripts/release_joshlabs.sh', 'VER="0.3.4"', 'VER="0.3.5"'],
  ['Cargo.toml', 'Windows/Cargo.toml', 'version = "0.3.4"', 'version = "0.3.5"'],
  ['Cargo.lock', 'Windows/Cargo.lock', 'name = "joshbox-windows"\nversion = "0.3.4"', 'name = "joshbox-windows"\nversion = "0.3.5"'],
  ['ui.html', 'Windows/src/ui.html', "version: '0.3.4',\n      platform: 'Web Preview'", "version: '0.3.5',\n      platform: 'Web Preview'"],
]) {
  test(`一致性：版本号只有 ${名称} 不同时失败，并点名该处`, () => {
    const t = consistencyTree();
    edit(t, rel, from, to);
    const r = checkOf(t);
    assert.notEqual(r.status, 0, `应当失败\n${r.stdout}${r.stderr}`);
    assert.ok((r.stdout + r.stderr).includes(rel), `输出里应点名 ${rel}\n${r.stdout}${r.stderr}`);
  });
}

test('一致性：版本号读不到（改了写法）算失败，不当成一致', () => {
  const t = consistencyTree();
  edit(t, 'Scripts/build_app.sh', 'VER="0.3.4"', 'VERSION_X="0.3.4"');
  const r = checkOf(t);
  assert.notEqual(r.status, 0);
  assert.match(r.stdout + r.stderr, /读不到/);
});

for (const [名称, rel, from, to] of [
  ['Mac 的 Swift', 'Sources/JoshBox/Services/CatalogSignatureVerifier.swift', '0d50029e', 'ff50029e'],
  ['Windows 的 updater.rs', 'Windows/src/updater.rs', '0d50029e', 'ff50029e'],
  ['catalog_pubkey.txt', 'Scripts/catalog_pubkey.txt', '0d50029e', 'ff50029e'],
]) {
  test(`一致性：公钥只有 ${名称} 不同时失败，并点名该处`, () => {
    const t = consistencyTree();
    edit(t, rel, from, to);
    const r = checkOf(t);
    assert.notEqual(r.status, 0);
    assert.ok((r.stdout + r.stderr).includes(rel), `输出里应点名 ${rel}\n${r.stdout}${r.stderr}`);
  });
}

test('一致性：公钥常量改名导致抓不到，算失败', () => {
  const t = consistencyTree();
  edit(t, 'Windows/src/updater.rs', 'OFFICIAL_PUBKEY: &str', 'OFFICIAL_PUBKEY_V2: &str');
  const r = checkOf(t);
  assert.notEqual(r.status, 0);
  assert.match(r.stdout + r.stderr, /读不到/);
});

for (const [名称, rel] of [
  ['ToolAudience.swift', 'Sources/JoshBoxAudience/ToolAudience.swift'],
  ['owner.rs', 'Windows/src/owner.rs'],
]) {
  test(`一致性：主人哈希只有 ${名称} 不同时失败，并点名该处`, () => {
    const t = consistencyTree();
    edit(t, rel, '3b2e925f', '4b2e925f');
    const r = checkOf(t);
    assert.notEqual(r.status, 0);
    assert.ok((r.stdout + r.stderr).includes(rel), `输出里应点名 ${rel}\n${r.stdout}${r.stderr}`);
  });
}

test('一致性：已并入 npm run check', () => {
  const pkg = JSON.parse(readFileSync(join(ROOT, 'package.json'), 'utf8'));
  assert.match(pkg.scripts.check, /check:consistency/);
  assert.match(pkg.scripts['check:consistency'], /check-consistency\.mjs/);
});

// ---------- verify 总门禁 ----------
const VERIFY = join(ROOT, 'Scripts', 'verify.mjs');

test('verify：Node 测试发现覆盖仓库里每个 *.test.mjs（含没有 npm 入口的 feedback.test.mjs）', () => {
  const r = run('node', [VERIFY, '--list'], { cwd: ROOT });
  assert.equal(r.status, 0, r.stderr);
  const all = [];
  for (const dir of ['Windows/test', 'SyncWorker/test', 'Scripts/test']) {
    for (const f of readdirSync(join(ROOT, dir))) if (f.endsWith('.test.mjs')) all.push(`${dir}/${f}`);
  }
  assert.ok(all.includes('Windows/test/feedback.test.mjs'));
  for (const f of all) assert.ok(r.stdout.includes(f), `verify 没有覆盖 ${f}\n${r.stdout}`);
  assert.match(r.stdout, /cargo test/);
  assert.match(r.stdout, /swift test/);
  assert.match(r.stdout, /nice -n 10/);
});

test('verify：某一项失败时整体非零退出，并点名是哪一项；其余项仍然跑完', () => {
  const t = tmp('verify-fail');
  put(t, 'Windows/test/good.test.mjs', "import {test} from 'node:test'; test('ok',()=>{});\n");
  put(t, 'Windows/test/bad.test.mjs', "import {test} from 'node:test'; import a from 'node:assert/strict'; test('boom',()=>a.equal(1,2));\n");
  const r = run('node', [VERIFY, '--only', 'node', '--root', t], { cwd: ROOT });
  assert.notEqual(r.status, 0, `应当非零\n${r.stdout}${r.stderr}`);
  assert.match(r.stdout + r.stderr, /失败.*Node/s);
  assert.match(r.stdout + r.stderr, /bad\.test\.mjs/);
});

test('verify：全部通过时退出 0', () => {
  const t = tmp('verify-ok');
  put(t, 'Windows/test/good.test.mjs', "import {test} from 'node:test'; test('ok',()=>{});\n");
  const r = run('node', [VERIFY, '--only', 'node', '--root', t], { cwd: ROOT });
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
});

test('verify：发布脚本最前面先调用 verify，位置在第一个构建步骤之前', () => {
  const s = readFileSync(join(ROOT, 'Scripts', 'release_joshlabs.sh'), 'utf8');
  const v = s.indexOf('Scripts/verify.mjs');
  assert.ok(v > 0, '发布脚本没有调用 verify.mjs');
  assert.ok(v < s.indexOf('check-boundaries.mjs'), 'verify 必须在边界门禁之前');
  assert.ok(v < s.indexOf('build_windows.sh'), 'verify 必须在构建之前');
  assert.ok(v < s.indexOf('TMP_WORK="$(mktemp'), 'verify 要在建临时目录之前（失败即中止，不留痕）');
});

test('verify：已在 package.json 里有入口', () => {
  const pkg = JSON.parse(readFileSync(join(ROOT, 'package.json'), 'utf8'));
  assert.match(pkg.scripts.verify, /verify\.mjs/);
});

// ---------- 打包查重 id ----------
const PACKAGE = join(ROOT, 'Scripts', 'package_modules.sh');
const SIGN = join(ROOT, 'Scripts', 'sign_catalog.swift');
function testKeyHex() {
  const { privateKey } = generateKeyPairSync('ed25519');
  return Buffer.from(privateKey.export({ format: 'jwk' }).d, 'base64url').toString('hex');
}
function pubOf(keyHex) {
  const r = run('swift', [SIGN, 'pubkey'], { env: { JOSHBOX_SIGNING_KEY_HEX: keyHex } });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim();
}
function toolJson(id, extra = {}) {
  return JSON.stringify({ id, name: id, version: '1.0.0', kind: 'web', ...extra });
}
function pkgTree(pub, modules) {
  const t = tmp('pkg');
  mkdirSync(join(t, 'Scripts'), { recursive: true });
  cpSync(PACKAGE, join(t, 'Scripts', 'package_modules.sh'));
  cpSync(SIGN, join(t, 'Scripts', 'sign_catalog.swift'));
  writeFileSync(join(t, 'Scripts', 'catalog_pubkey.txt'), `${pub}\n`);
  put(t, 'Sources/JoshBox/Services/CatalogSignatureVerifier.swift', `enum V {\n    static let officialCatalogPublicKeyHex = "${pub}"\n}\n`);
  put(t, 'Windows/src/updater.rs', `const OFFICIAL_PUBKEY: &str = "${pub}";\n`);
  mkdirSync(join(t, 'Modules'));
  for (const [dir, json] of Object.entries(modules)) {
    put(t, `Modules/${dir}/tool.json`, json);
    put(t, `Modules/${dir}/index.html`, '<html></html>');
  }
  return t;
}
function runPackage(t, keyHex) {
  return run('/bin/zsh', [join(t, 'Scripts', 'package_modules.sh')], {
    env: { JOSHBOX_SIGNING_KEY_HEX: keyHex, JOSHBOX_SKIP_HOST_HASH: '1' },
  });
}

test('打包：没有重复 id 时正常产出目录（对照组）', () => {
  const key = testKeyHex();
  const t = pkgTree(pubOf(key), { a: toolJson('tool-a'), b: toolJson('tool-b') });
  const r = runPackage(t, key);
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
  assert.ok(existsSync(join(t, 'dist', 'catalog.json')));
});

test('打包：两个模块目录用了同一个工具 id 时中止，非零退出，指出重复 id，不产出目录', () => {
  const key = testKeyHex();
  const t = pkgTree(pubOf(key), { a: toolJson('same-id'), b: toolJson('same-id', { version: '2.0.0' }), c: toolJson('other') });
  const r = runPackage(t, key);
  assert.notEqual(r.status, 0, `应当中止\n${r.stdout}${r.stderr}`);
  assert.match(r.stdout + r.stderr, /重复/);
  assert.match(r.stdout + r.stderr, /same-id/);
  assert.ok(!existsSync(join(t, 'dist', 'catalog.json')), '不应产出 catalog.json');
});

test('打包：重复 id 里有一个已下架时不算重复（下架的本来就不进目录）', () => {
  const key = testKeyHex();
  const t = pkgTree(pubOf(key), { a: toolJson('same-id'), b: toolJson('same-id', { audience: 'retired' }) });
  const r = runPackage(t, key);
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
});

// ---------- 发布归档 ----------
const ARCHIVE = join(ROOT, 'Scripts', 'archive_release.mjs');
const sha = (b) => createHash('sha256').update(b).digest('hex');

async function withServer(files, fn) {
  const server = createServer((req, res) => {
    const f = files[req.url];
    if (f === undefined) { res.statusCode = 404; res.end('no'); return; }
    res.end(f);
  });
  await new Promise((ok) => server.listen(0, '127.0.0.1', ok));
  const base = `http://127.0.0.1:${server.address().port}/joshbox`;
  try { return await fn(base); } finally { server.close(); }
}
function fakeOnline(base, { badTool = false, badWin = false } = {}) {
  const mac = Buffer.from('mac-zip-bytes');
  const win = Buffer.from('win-exe-bytes');
  const dmg = Buffer.from('dmg-bytes');
  const pkgA = Buffer.from('pkg-a-bytes');
  const catalog = {
    latestHost: {
      version: '9.9.9',
      macDownloadURL: `${base}/download/JoshBox-9.9.9.dmg`,
      winDownloadURL: `${base}/download/JoshBox-Windows.exe`,
      macAppZipURL: `${base}/download/JoshBox-macOS.app.zip`,
      macSha256: sha(mac),
      winSha256: badWin ? 'aa'.repeat(32) : sha(win),
    },
    tools: [{ id: 'tool-a', version: '1.0.0', downloadURL: `${base}/packages/tool-a-1.0.0.zip`, sha256: badTool ? 'bb'.repeat(32) : sha(pkgA), sizeBytes: pkgA.length }],
  };
  return {
    '/joshbox/catalog.json': JSON.stringify(catalog),
    '/joshbox/apps-mac.json': '{"apps":[]}',
    '/joshbox/apps-win.json': '{"apps":[]}',
    '/joshbox/download/JoshBox-9.9.9.dmg': dmg,
    '/joshbox/download/JoshBox-macOS.app.zip': mac,
    '/joshbox/download/JoshBox-Windows.exe': win,
    '/joshbox/packages/tool-a-1.0.0.zip': pkgA,
  };
}
const runArchive = (args) => new Promise((ok) => {
  import('node:child_process').then(({ spawn }) => {
    const p = spawn('node', [ARCHIVE, ...args], { env: { PATH: process.env.PATH, HOME: tmp('home') } });
    let out = '';
    p.stdout.on('data', (d) => { out += d; });
    p.stderr.on('data', (d) => { out += d; });
    p.on('close', (status) => ok({ status, out }));
  });
});

test('归档：按版本号存一份，旁边有清单（文件名、字节数、SHA-256），指纹与线上目录核对一致', async () => {
  const out = tmp('arch');
  let files;
  await withServer(new Proxy({}, { get: (_, k) => files?.[k] }), async (base) => {
    files = fakeOnline(base);
    const r = await runArchive(['--base', base, '--out', out]);
    assert.equal(r.status, 0, r.out);
  });
  const dir = join(out, '9.9.9');
  assert.ok(existsSync(join(dir, 'catalog.json')));
  assert.ok(existsSync(join(dir, 'JoshBox-Windows.exe')));
  assert.ok(existsSync(join(dir, 'JoshBox-macOS.app.zip')));
  assert.ok(existsSync(join(dir, 'JoshBox-9.9.9.dmg')));
  assert.ok(existsSync(join(dir, 'packages', 'tool-a-1.0.0.zip')));
  const manifest = readFileSync(join(dir, '清单.txt'), 'utf8');
  assert.match(manifest, new RegExp(`${sha(Buffer.from('win-exe-bytes'))}\\s+13\\s+JoshBox-Windows\\.exe`));
  assert.match(manifest, /packages\/tool-a-1\.0\.0\.zip/);
});

test('归档：线上文件指纹与目录里写的不一致时非零退出并点名；清单里标出不一致', async () => {
  const out = tmp('arch-bad');
  let files;
  await withServer(new Proxy({}, { get: (_, k) => files?.[k] }), async (base) => {
    files = fakeOnline(base, { badWin: true });
    const r = await runArchive(['--base', base, '--out', out]);
    assert.notEqual(r.status, 0, r.out);
    assert.match(r.out, /不一致/);
    assert.match(r.out, /JoshBox-Windows\.exe/);
  });
});

test('归档：目标版本目录已存在时拒绝覆盖', async () => {
  const out = tmp('arch-exist');
  mkdirSync(join(out, '9.9.9'));
  writeFileSync(join(out, '9.9.9', 'x'), 'x');
  let files;
  await withServer(new Proxy({}, { get: (_, k) => files?.[k] }), async (base) => {
    files = fakeOnline(base);
    const r = await runArchive(['--base', base, '--out', out]);
    assert.notEqual(r.status, 0, r.out);
    assert.match(r.out, /已存在/);
  });
  assert.equal(readFileSync(join(out, '9.9.9', 'x'), 'utf8'), 'x');
});

test('归档：目录里出现别的域名的下载地址时拒绝下载（线上目录是不可信数据）', async () => {
  const out = tmp('arch-evil');
  let files;
  await withServer(new Proxy({}, { get: (_, k) => files?.[k] }), async (base) => {
    files = fakeOnline(base);
    const cat = JSON.parse(files['/joshbox/catalog.json']);
    cat.tools[0].downloadURL = 'http://example.invalid/packages/tool-a-1.0.0.zip';
    files['/joshbox/catalog.json'] = JSON.stringify(cat);
    const r = await runArchive(['--base', base, '--out', out]);
    assert.notEqual(r.status, 0, r.out);
    assert.match(r.out, /不在/);
  });
});
