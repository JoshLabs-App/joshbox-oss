// 防误伤护栏测试：签名脚本不悄悄换钥匙、打包不覆盖公钥、清理模块不碰受保护目录。
// 全部在临时 HOME / 临时沙盒里跑：不读真实私钥目录，清理一律只用预览模式，不删任何东西。
// 用 JOSHBOX_TEST_ROOT 指向别的源码树（例如修复前的快照）可以复现"红"。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { generateKeyPairSync } from 'node:crypto';
import {
  cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, utimesSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(process.env.JOSHBOX_TEST_ROOT || join(HERE, '..', '..'));
const SIGN = join(ROOT, 'Scripts', 'sign_catalog.swift');
const PACKAGE = join(ROOT, 'Scripts', 'package_modules.sh');
const CLEAN = join(ROOT, 'Modules', 'build-cleaner', 'clean.sh');

const made = [];
function tmp(prefix) {
  const d = mkdtempSync(join(tmpdir(), `jb-guard-${prefix}-`));
  made.push(d);
  return d;
}
process.on('exit', () => { for (const d of made) rmSync(d, { recursive: true, force: true }); });

function run(cmd, args, { home, env = {}, cwd } = {}) {
  return spawnSync(cmd, args, {
    cwd,
    encoding: 'utf8',
    env: { PATH: process.env.PATH, HOME: home, TMPDIR: tmpdir(), ...env },
    timeout: 300000,
  });
}

// 测试钥匙：现场生成，与真实钥匙无关
function testKeyHex() {
  const { privateKey } = generateKeyPairSync('ed25519');
  return Buffer.from(privateKey.export({ format: 'jwk' }).d, 'base64url').toString('hex');
}

function listAll(dir) {
  const out = [];
  const walk = (d) => {
    for (const e of readdirSync(d, { withFileTypes: true })) {
      const p = join(d, e.name);
      out.push(p);
      if (e.isDirectory()) walk(p);
    }
  };
  walk(dir);
  return out;
}

// ---------- 签名 ----------

test('签名：临时 HOME 没有钥匙时非零退出，且不生成钥匙文件', () => {
  const home = tmp('home-nokey');
  const r = run('swift', [SIGN, 'pubkey'], { home });
  assert.notEqual(r.status, 0, `应当非零退出，实际 ${r.status}\n${r.stdout}${r.stderr}`);
  assert.ok(!existsSync(join(home, '.config', 'joshbox')), '不应生成 ~/.config/joshbox');
  assert.deepEqual(listAll(home).filter((p) => /catalog_ed25519|\.key$/.test(p)), [], '不应生成任何钥匙文件');
  const s = run('swift', [SIGN, 'sign', '/dev/null'], { home });
  assert.notEqual(s.status, 0, 'sign 也必须在缺钥匙时失败');
  assert.ok(!existsSync(join(home, '.config', 'joshbox')));
});

test('签名：显式 create-key 加确认参数才新建，并打印警告；已存在时拒绝覆盖', () => {
  const home = tmp('home-create');
  const bare = run('swift', [SIGN, 'create-key'], { home });
  assert.notEqual(bare.status, 0, '不带确认参数必须失败');
  assert.ok(!existsSync(join(home, '.config', 'joshbox')));
  const ok = run('swift', [SIGN, 'create-key', '--i-understand-new-key-breaks-clients'], { home });
  assert.equal(ok.status, 0, ok.stderr);
  assert.match(ok.stderr, /新钥匙会让所有已装客户端拒收更新/);
  assert.ok(existsSync(join(home, '.config', 'joshbox', 'catalog_ed25519.key')));
  const again = run('swift', [SIGN, 'create-key', '--i-understand-new-key-breaks-clients'], { home });
  assert.notEqual(again.status, 0, '已有钥匙时不得覆盖');
});

// 临时源码树：只放打包脚本、签名脚本、公钥文件和两处写死公钥的客户端文件，Modules 为空
function packageTree(pinnedPub) {
  const t = tmp('pkgtree');
  mkdirSync(join(t, 'Scripts'), { recursive: true });
  mkdirSync(join(t, 'Modules'));
  mkdirSync(join(t, 'Sources', 'JoshBox', 'Services'), { recursive: true });
  mkdirSync(join(t, 'Windows', 'src'), { recursive: true });
  cpSync(PACKAGE, join(t, 'Scripts', 'package_modules.sh'));
  cpSync(SIGN, join(t, 'Scripts', 'sign_catalog.swift'));
  writeFileSync(join(t, 'Scripts', 'catalog_pubkey.txt'), `${pinnedPub}\n`);
  writeFileSync(join(t, 'Sources', 'JoshBox', 'Services', 'CatalogSignatureVerifier.swift'),
    `enum V {\n    static let officialCatalogPublicKeyHex = "${pinnedPub}"\n}\n`);
  writeFileSync(join(t, 'Windows', 'src', 'updater.rs'),
    `const OFFICIAL_PUBKEY: &str = "${pinnedPub}";\n`);
  return t;
}

function pubOf(home, keyHex) {
  const r = run('swift', [SIGN, 'pubkey'], { home, env: { JOSHBOX_SIGNING_KEY_HEX: keyHex } });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim();
}

test('打包：签名公钥与客户端写死的不一致时中止，catalog_pubkey.txt 不变，不产出目录', () => {
  const home = tmp('home-pkg');
  const keyHex = testKeyHex();
  const wrongPinned = 'ab'.repeat(32); // 写死的是另一把
  const t = packageTree(wrongPinned);
  const before = readFileSync(join(t, 'Scripts', 'catalog_pubkey.txt'), 'utf8');
  const r = run('/bin/zsh', [join(t, 'Scripts', 'package_modules.sh')], {
    home, env: { JOSHBOX_SIGNING_KEY_HEX: keyHex, JOSHBOX_SKIP_HOST_HASH: '1' },
  });
  assert.notEqual(r.status, 0, `应当中止，实际 ${r.status}\n${r.stdout}${r.stderr}`);
  assert.equal(readFileSync(join(t, 'Scripts', 'catalog_pubkey.txt'), 'utf8'), before, 'catalog_pubkey.txt 被改了');
  assert.ok(!existsSync(join(t, 'dist', 'catalog.json')), '不应产出 catalog.json');
});

// 接缝：公钥常量被验签分支留在 updater.rs，打包用正则去抓。抓不到（文件挪了 / 常量改名）必须中止，不能当成一致放行。
for (const [名称, 改法] of [
  ['updater.rs 被挪走', (t) => rmSync(join(t, 'Windows', 'src', 'updater.rs'))],
  ['常量改名', (t, pub) => writeFileSync(join(t, 'Windows', 'src', 'updater.rs'), `const OFFICIAL_PUBKEY_V2: &str = "${pub}";\n`)],
  ['常量类型写法变了', (t, pub) => writeFileSync(join(t, 'Windows', 'src', 'updater.rs'), `pub const OFFICIAL_PUBKEY: &'static str = "${pub}";\n`)],
]) {
  test(`打包：Windows 端抓不到公钥（${名称}）时中止，不产出目录，catalog_pubkey.txt 不变`, () => {
    const home = tmp('home-pkg-seam');
    const keyHex = testKeyHex();
    const pub = pubOf(home, keyHex); // Mac 端与 txt 都是对的，只有 Windows 端读不到
    const t = packageTree(pub);
    改法(t, pub);
    const before = readFileSync(join(t, 'Scripts', 'catalog_pubkey.txt'), 'utf8');
    const r = run('/bin/zsh', [join(t, 'Scripts', 'package_modules.sh')], {
      home, env: { JOSHBOX_SIGNING_KEY_HEX: keyHex, JOSHBOX_SKIP_HOST_HASH: '1' },
    });
    assert.equal(r.status, 5, `应当以 5 中止，实际 ${r.status}\n${r.stdout}${r.stderr}`);
    assert.match(r.stderr, /Windows: <读不到>/);
    assert.equal(readFileSync(join(t, 'Scripts', 'catalog_pubkey.txt'), 'utf8'), before);
    assert.ok(!existsSync(join(t, 'dist', 'catalog.json')), '不应产出 catalog.json');
  });
}

test('打包：仓库里真实的 updater.rs 与 Mac 校验器，用打包脚本同款正则都抓得到，且与 catalog_pubkey.txt 一致', () => {
  const win = readFileSync(join(ROOT, 'Windows', 'src', 'updater.rs'), 'utf8').match(/OFFICIAL_PUBKEY: &str = "([0-9a-f]{64})"/);
  const mac = readFileSync(join(ROOT, 'Sources', 'JoshBox', 'Services', 'CatalogSignatureVerifier.swift'), 'utf8').match(/officialCatalogPublicKeyHex = "([0-9a-f]{64})"/);
  const txt = readFileSync(join(ROOT, 'Scripts', 'catalog_pubkey.txt'), 'utf8').trim();
  assert.ok(win, 'updater.rs 里抓不到 OFFICIAL_PUBKEY');
  assert.ok(mac, 'CatalogSignatureVerifier.swift 里抓不到公钥');
  assert.equal(win[1], mac[1]);
  assert.equal(win[1], txt);
});

test('打包：公钥一致时正常签名，catalog_pubkey.txt 保持不变', () => {
  const home = tmp('home-pkg-ok');
  const keyHex = testKeyHex();
  const pub = pubOf(home, keyHex);
  const t = packageTree(pub);
  const before = readFileSync(join(t, 'Scripts', 'catalog_pubkey.txt'), 'utf8');
  const r = run('/bin/zsh', [join(t, 'Scripts', 'package_modules.sh')], {
    home, env: { JOSHBOX_SIGNING_KEY_HEX: keyHex, JOSHBOX_SKIP_HOST_HASH: '1' },
  });
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
  const cat = JSON.parse(readFileSync(join(t, 'dist', 'catalog.json'), 'utf8'));
  assert.equal(cat.publicKey, pub);
  assert.equal(readFileSync(join(t, 'Scripts', 'catalog_pubkey.txt'), 'utf8'), before);
});

// ---------- 清理模块（只用预览模式） ----------

function sandbox() {
  const root = tmp('clean-root');
  const home = tmp('clean-home');
  const touch = (rel, { old = false } = {}) => {
    const p = join(root, rel);
    mkdirSync(dirname(p), { recursive: true });
    writeFileSync(p, 'x');
    if (old) { const t = new Date(Date.now() - 30 * 86400e3); utimesSync(p, t, t); }
    return p;
  };
  return { root, home, touch };
}

function preview(sb, extra = []) {
  return run('/bin/bash', [CLEAN, '--preview', `--root=${sb.root}`, ...extra], { home: sb.home });
}

test('清理：带 .no-clean 的项目里的 .aab / .apk / __pycache__ 不被列出；对照项目会被列出', () => {
  const sb = sandbox();
  sb.touch('keep/.no-clean', { old: true });
  sb.touch('keep/app/release.aab', { old: true });
  sb.touch('keep/app/debug.apk', { old: true });
  sb.touch('keep/py/__pycache__/m.pyc', { old: true });
  sb.touch('plain/package.json', { old: true });
  sb.touch('plain/out/control.aab', { old: true });
  const r = preview(sb);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /可回收 .*control\.aab/, '对照：普通项目的 .aab 应被列出');
  assert.doesNotMatch(r.stdout, /可回收 [^\n]*release\.aab/);
  assert.doesNotMatch(r.stdout, /可回收 [^\n]*debug\.apk/);
  assert.doesNotMatch(r.stdout, /可回收 [^\n]*keep\/py\/__pycache__/);
});

test('清理：凭据库 00 与 TEMP 里的 .ipa / .apk 不被列出', () => {
  const sb = sandbox();
  sb.touch('00/signing/app.ipa', { old: true });
  sb.touch('TEMP/wt/build.apk', { old: true });
  sb.touch('plain/package.json', { old: true });
  sb.touch('plain/out/control.ipa', { old: true });
  const r = preview(sb);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /可回收 .*control\.ipa/, '对照：普通项目的 .ipa 应被列出');
  assert.doesNotMatch(r.stdout, /可回收 [^\n]*00\/signing\/app\.ipa/);
  assert.doesNotMatch(r.stdout, /可回收 [^\n]*TEMP\/wt\/build\.apk/);
});

test('清理：阈值 0 或负数报错，不扫描', () => {
  const sb = sandbox();
  sb.touch('plain/package.json');
  for (const v of ['0', '-1', 'abc']) {
    const r = preview(sb, [`--stale-days=${v}`]);
    assert.notEqual(r.status, 0, `--stale-days=${v} 应当报错\n${r.stdout}`);
    assert.doesNotMatch(r.stdout, /开始扫描/);
  }
  const env = run('/bin/bash', [CLEAN, '--preview', `--root=${sb.root}`], {
    home: sb.home, env: { JOSHBOX_FIELD_STALE_DAYS: '0' },
  });
  assert.notEqual(env.status, 0, '环境变量设 0 也应报错');
});

test('清理：阈值 1 时刚改过的项目的 node_modules 不被列出；沉寂项目的会被列出', () => {
  const sb = sandbox();
  sb.touch('active/package.json'); // 刚改过
  sb.touch('active/node_modules/dep/index.js');
  sb.touch('stale/package.json', { old: true });
  sb.touch('stale/node_modules/dep/index.js', { old: true });
  const r = preview(sb, ['--stale-days=1']);
  assert.equal(r.status, 0, r.stderr);
  assert.doesNotMatch(r.stdout, /可回收 [^\n]*active\/node_modules/);
  assert.match(r.stdout, /可回收 [^\n]*stale\/node_modules/);
});

// ---------- Windows 打包：用已测过的现成程序 ----------
// 只用临时目录、假 exe、假编译命令；不联网、不真编译。

import { createHash } from 'node:crypto';
import { chmodSync } from 'node:fs';

const BUILD_WIN = join(ROOT, 'Scripts', 'build_windows.sh');

// 临时源码树 + 假的 brew / rustc / cargo（cargo 被调用会留下记录并造出一个"编译产物"）
function winTree() {
  const t = tmp('wintree');
  mkdirSync(join(t, 'Scripts'), { recursive: true });
  mkdirSync(join(t, 'Windows'), { recursive: true });
  cpSync(BUILD_WIN, join(t, 'Scripts', 'build_windows.sh'));
  const bin = join(t, 'fakebin');
  mkdirSync(bin);
  const fake = (name, body) => {
    writeFileSync(join(bin, name), `#!/bin/sh\n${body}\n`);
    chmodSync(join(bin, name), 0o755);
  };
  fake('brew', `echo ${t}/fakellvm`);
  fake('rustc', `echo ${t}/fakerust`);
  fake('cargo', `echo "$@" >> "${t}/cargo-called.log"\n` +
    `mkdir -p "${t}/Windows/target/x86_64-pc-windows-msvc/release"\n` +
    `printf 'compiled-by-fake-cargo' > "${t}/Windows/target/x86_64-pc-windows-msvc/release/joshbox-windows.exe"`);
  return { t, bin, out: join(t, 'build', 'JoshBox-Windows.exe'), cargoLog: join(t, 'cargo-called.log') };
}

function runWin(tree, env = {}) {
  return run('/bin/zsh', [join(tree.t, 'Scripts', 'build_windows.sh')], {
    home: tmp('home-win'),
    env: { PATH: `${tree.bin}:/usr/bin:/bin`, ...env },
  });
}

function fakeExe(content = 'tested-on-real-windows') {
  const d = tmp('prebuilt');
  const f = join(d, 'JoshBox-Windows-0.3.4.exe');
  writeFileSync(f, content);
  return { file: f, sha: createHash('sha256').update(content).digest('hex'), content };
}

test('Windows 打包：给对的现成程序和对的指纹，用它且不调用编译', () => {
  const tree = winTree();
  const p = fakeExe();
  const r = runWin(tree, { JOSHBOX_WIN_PREBUILT_EXE: p.file, JOSHBOX_WIN_PREBUILT_SHA256: p.sha.toUpperCase() });
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
  assert.equal(readFileSync(tree.out, 'utf8'), p.content, '产物应是现成程序');
  assert.ok(!existsSync(tree.cargoLog), '不应调用编译');
});

test('Windows 打包：指纹不符时失败且不产出', () => {
  const tree = winTree();
  const p = fakeExe();
  const r = runWin(tree, { JOSHBOX_WIN_PREBUILT_EXE: p.file, JOSHBOX_WIN_PREBUILT_SHA256: 'ab'.repeat(32) });
  assert.notEqual(r.status, 0, `${r.stdout}${r.stderr}`);
  assert.ok(!existsSync(tree.out), '不应产出');
  assert.ok(!existsSync(tree.cargoLog), '失败后也不应退回去编译');
});

test('Windows 打包：只给现成程序不给指纹，失败且不产出', () => {
  const tree = winTree();
  const p = fakeExe();
  const r = runWin(tree, { JOSHBOX_WIN_PREBUILT_EXE: p.file });
  assert.notEqual(r.status, 0, `${r.stdout}${r.stderr}`);
  assert.ok(!existsSync(tree.out));
  assert.ok(!existsSync(tree.cargoLog));
});

test('Windows 打包：现成程序文件不存在，失败且不产出', () => {
  const tree = winTree();
  const r = runWin(tree, { JOSHBOX_WIN_PREBUILT_EXE: join(tmp('none'), 'nope.exe'), JOSHBOX_WIN_PREBUILT_SHA256: 'ab'.repeat(32) });
  assert.notEqual(r.status, 0);
  assert.ok(!existsSync(tree.out));
  assert.ok(!existsSync(tree.cargoLog));
});

test('Windows 打包：两个变量都不设，走原路径（假编译命令被调用）', () => {
  const tree = winTree();
  const r = runWin(tree);
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
  assert.ok(existsSync(tree.cargoLog), '应调用编译');
  assert.match(readFileSync(tree.cargoLog, 'utf8'), /xwin build --release --target x86_64-pc-windows-msvc/);
  assert.equal(readFileSync(tree.out, 'utf8'), 'compiled-by-fake-cargo');
});

// ---------- 新旧清单逐条对比（Scripts/compare-catalogs.mjs）----------
// 只用临时目录里的假清单。

const COMPARE = join(ROOT, 'Scripts', 'compare-catalogs.mjs');
const BASE = 'https://example.test/joshbox';

function fakeTool(id, version, extra = {}) {
  return {
    id, name: id, summary: `${id} 说明`, category: '测试', kind: 'web', runtime: 'link', icon: 'x',
    version, sizeBytes: 100, sha256: 'aa'.repeat(32), source: 'official', homepage: `https://example.test/${id}`,
    downloadURL: `${BASE}/packages/${id}-${version}.zip`, ...extra,
  };
}

function fakeCatalog(tools, hostVersion = '0.3.3', over = {}) {
  return {
    schemaVersion: 2, name: '测试目录', updatedAt: '2026-12-01T00:00:00Z', publicKey: 'cd'.repeat(32), signature: 'ef'.repeat(64),
    latestHost: {
      version: hostVersion, macDownloadURL: `${BASE}/download/JoshBox-${hostVersion}.dmg`,
      winDownloadURL: `${BASE}/download/JoshBox-Windows.exe`, macAppZipURL: `${BASE}/download/JoshBox-macOS.app.zip`,
      macSha256: '11'.repeat(32), winSha256: '22'.repeat(32),
    },
    tools, ...over,
  };
}

function baseTools() {
  return [
    fakeTool('build-cleaner', '1.1.0', { kind: 'command', runtime: 'builtin', audience: 'owner' }),
    fakeTool('joshmoney', '1.1.0'),
    fakeTool('keep-awake', '1.1.0', { kind: 'command', runtime: 'builtin' }),
  ];
}

function compareRun(oldC, newC, args = []) {
  const d = tmp('catcmp');
  writeFileSync(join(d, 'old.json'), JSON.stringify(oldC));
  writeFileSync(join(d, 'new.json'), JSON.stringify(newC));
  return run('node', [COMPARE, join(d, 'old.json'), join(d, 'new.json'), ...args], { home: tmp('home-cmp') });
}

const clone = (x) => JSON.parse(JSON.stringify(x));

test('清单对比：两份完全相同，通过', () => {
  const c = fakeCatalog(baseTools());
  const r = compareRun(c, clone(c));
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
});

test('清单对比：只在声明范围内变（版本、新增、消失、主程序），通过；只变哈希的单独列出不算失败', () => {
  const oldC = fakeCatalog(baseTools());
  const t = baseTools();
  t[0] = fakeTool('build-cleaner', '1.1.1', { kind: 'command', runtime: 'builtin', audience: 'owner', sha256: 'bb'.repeat(32), sizeBytes: 200 });
  t.splice(1, 1); // joshmoney 消失
  t.push(fakeTool('openbizbooks', '1.2.0'));
  t[1] = { ...t[1], sha256: 'cc'.repeat(32), sizeBytes: 999 }; // keep-awake 只变哈希
  const newC = fakeCatalog(t, '0.3.4');
  newC.latestHost.macSha256 = '33'.repeat(32);
  const r = compareRun(oldC, newC, [
    '--version', 'build-cleaner=1.1.0:1.1.1', '--add', 'openbizbooks', '--remove', 'joshmoney', '--host', '0.3.3:0.3.4',
  ]);
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /只有哈希.*keep-awake/s);
});

test('清单对比：用声明文件 --allow 与命令行选项等效', () => {
  const oldC = fakeCatalog(baseTools());
  const t = baseTools();
  t[0] = fakeTool('build-cleaner', '1.1.1', { kind: 'command', runtime: 'builtin', audience: 'owner' });
  const newC = fakeCatalog(t);
  const d = tmp('allow');
  writeFileSync(join(d, 'allow.json'), JSON.stringify({ versions: { 'build-cleaner': ['1.1.0', '1.1.1'] } }));
  const r = compareRun(oldC, newC, ['--allow', join(d, 'allow.json')]);
  assert.equal(r.status, 0, `${r.stdout}${r.stderr}`);
});

test('清单对比：版本偷偷变了（没声明），失败', () => {
  const oldC = fakeCatalog(baseTools());
  const t = baseTools();
  t[2] = fakeTool('keep-awake', '1.1.1', { kind: 'command', runtime: 'builtin' });
  const r = compareRun(oldC, fakeCatalog(t));
  assert.equal(r.status, 1, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /keep-awake 版本变了/);
});

test('清单对比：版本变得与声明不一致（声明 1.1.1 实际 1.1.2），失败', () => {
  const oldC = fakeCatalog(baseTools());
  const t = baseTools();
  t[0] = fakeTool('build-cleaner', '1.1.2', { kind: 'command', runtime: 'builtin', audience: 'owner' });
  const r = compareRun(oldC, fakeCatalog(t), ['--version', 'build-cleaner=1.1.0:1.1.1']);
  assert.equal(r.status, 1, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /build-cleaner 版本变了：1\.1\.0 → 1\.1\.2/);
});

test('清单对比：给谁看从主人专用变成所有人，失败（即使版本声明了）', () => {
  const oldC = fakeCatalog(baseTools());
  const t = baseTools();
  t[0] = fakeTool('build-cleaner', '1.1.1', { kind: 'command', runtime: 'builtin' }); // 去掉 audience=owner，缺省即所有人
  const r = compareRun(oldC, fakeCatalog(t), ['--version', 'build-cleaner=1.1.0:1.1.1']);
  assert.equal(r.status, 1, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /audience.*owner → public/);
});

test('清单对比：多一个没声明的条目，失败', () => {
  const oldC = fakeCatalog(baseTools());
  const r = compareRun(oldC, fakeCatalog([...baseTools(), fakeTool('sneaky', '1.0.0')]));
  assert.equal(r.status, 1, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /多出未声明的条目：sneaky/);
});

test('清单对比：少一个没声明的条目，失败', () => {
  const oldC = fakeCatalog(baseTools());
  const r = compareRun(oldC, fakeCatalog(baseTools().slice(0, 2)));
  assert.equal(r.status, 1, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /少了未声明的条目：keep-awake/);
});

test('清单对比：主程序版本与声明不符，失败；未声明却变了，也失败', () => {
  const oldC = fakeCatalog(baseTools());
  const newC = fakeCatalog(baseTools(), '0.3.5');
  const bad = compareRun(oldC, newC, ['--host', '0.3.3:0.3.4']);
  assert.equal(bad.status, 1, `${bad.stdout}${bad.stderr}`);
  assert.match(bad.stdout, /主程序版本与声明不符/);
  const undeclared = compareRun(oldC, newC);
  assert.equal(undeclared.status, 1, `${undeclared.stdout}${undeclared.stderr}`);
});

test('清单对比：同一个 id 出现两次，失败', () => {
  const oldC = fakeCatalog(baseTools());
  const newC = fakeCatalog([...baseTools(), fakeTool('joshmoney', '1.1.0')]);
  const r = compareRun(oldC, newC);
  assert.equal(r.status, 1, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /出现了不止一次/);
});

test('清单对比：下载地址的域名变了，失败；包文件名随版本变不算', () => {
  const oldC = fakeCatalog(baseTools());
  const t = baseTools();
  t[1] = { ...t[1], downloadURL: 'https://evil.test/joshbox/packages/joshmoney-1.1.0.zip' };
  const r = compareRun(oldC, fakeCatalog(t));
  assert.equal(r.status, 1, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /域名或目录前缀变了/);
});

test('清单对比：声明了却没发生的变化，失败；用法错误退出 2', () => {
  const c = fakeCatalog(baseTools());
  const r = compareRun(c, clone(c), ['--add', 'openbizbooks']);
  assert.equal(r.status, 1, `${r.stdout}${r.stderr}`);
  assert.match(r.stdout, /声明了允许新增 openbizbooks/);
  const u = run('node', [COMPARE, '/nonexistent-a.json'], { home: tmp('home-cmp2') });
  assert.equal(u.status, 2);
});
