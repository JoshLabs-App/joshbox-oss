#!/usr/bin/env node
// Windows 界面「动态按钮」点击回归（Mac 上用本机 Chrome 无头内核 + DevTools 协议，零第三方依赖，需要 Node 22+）。
//
// 做法：加载 Windows/src/ui.html，用假宿主（window.chrome.webview / window.ipc，与 wry 在 Windows 上注入的形状一致）
// 记录界面发给宿主的每一条消息；用 Input.dispatchMouseEvent 真点击每种动态列表里的每个按钮，
// 断言发出的消息等于 0.3.3（内联 onclick 版）的行为；再点「没有处理器的地方」，断言什么也不发、页面无报错。
// 删除 / 清理 / 安装类按钮只会打到假宿主，不会真执行任何东西。
//
// 用法：
//   node Scripts/win-ui-click-test.mjs                       # 测当前工作区的 Windows/src/ui.html
//   node Scripts/win-ui-click-test.mjs --rev fcb5f39         # 测某个提交里的 ui.html（0.3.3 旧版）
//   node Scripts/win-ui-click-test.mjs --mutate-no-delegation # 删掉事件委托监听器的变异副本（应当失败）
//   node Scripts/win-ui-click-test.mjs --html /path/ui.html  # 测指定文件（同目录需有 tokens.css）
// 可选：--chrome <路径>（默认 /Applications/Google Chrome.app）、--verbose。
// 退出码：全过 0；有失败 1；环境问题 2。
import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const argv = process.argv.slice(2);
const opt = (k) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : null; };
const flag = (k) => argv.includes(k);
const CHROME = opt('--chrome') || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const VERBOSE = flag('--verbose');

// ---------- 准备被测页面（放进临时目录，不动仓库文件） ----------
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'win-ui-click-'));
let label = '当前工作区';
const rev = opt('--rev');
if (rev) {
  for (const f of ['ui.html', 'tokens.css']) {
    fs.writeFileSync(path.join(work, f), execFileSync('git', ['show', `${rev}:Windows/src/${f}`], { cwd: ROOT, maxBuffer: 1 << 26 }));
  }
  label = `提交 ${rev}`;
} else if (opt('--html')) {
  const src = path.resolve(opt('--html'));
  fs.copyFileSync(src, path.join(work, 'ui.html'));
  const css = path.join(path.dirname(src), 'tokens.css');
  if (fs.existsSync(css)) fs.copyFileSync(css, path.join(work, 'tokens.css'));
  label = src;
} else {
  fs.copyFileSync(path.join(ROOT, 'Windows/src/ui.html'), path.join(work, 'ui.html'));
  fs.copyFileSync(path.join(ROOT, 'Windows/src/tokens.css'), path.join(work, 'tokens.css'));
}
if (flag('--mutate-no-delegation')) {
  const p = path.join(work, 'ui.html');
  const src = fs.readFileSync(p, 'utf8');
  const re = /\['click', 'change'\]\.forEach\(type => \{[\s\S]*?\n\}\);\n/;
  if (!re.test(src)) { console.error('变异失败：找不到事件委托监听器'); process.exit(2); }
  fs.writeFileSync(p, src.replace(re, '/* 委托监听器已删除（变异副本） */\n'));
  label += '（已删除事件委托监听器）';
}
const PAGE_URL = pathToFileURL(path.join(work, 'ui.html')).href;

// ---------- 假宿主的样例数据 ----------
const now = Date.now();
const dev = { deviceId: 'dev-1', deviceName: 'TestPC' };
const ITEMS = [
  { id: 't1', kind: 'text', title: 'T1MARK', mimeType: 'text/plain', textContent: 'T1MARK plain text', sizeBytes: 17, createdAt: now, ...dev },
  { id: 't3', kind: 'text', title: 'call me one', mimeType: 'text/plain', textContent: 'call me one', sizeBytes: 11, createdAt: now, ...dev },
  { id: 'u1', kind: 'text', title: 'URLMARK', mimeType: 'text/plain', textContent: 'https://example.com/a?b=1&c=2', sizeBytes: 29, createdAt: now, ...dev },
  { id: 'a&b"c<d>', kind: 'text', title: 'SPECIALMARK', mimeType: 'text/plain', textContent: 'SPECIALMARK', sizeBytes: 11, createdAt: now, ...dev },
  { id: 'i1', kind: 'image', title: 'IMGMARK.png', mimeType: 'image/png', textContent: '', sizeBytes: 10, createdAt: now, ...dev },
  { id: 'fl1', kind: 'file', title: 'FILEMARK.zip', mimeType: 'application/zip', textContent: '', sizeBytes: 10, createdAt: now, ...dev },
];
const FAVS = [
  { id: 'f1', title: 'call me one', textContent: 'call me one', isPinned: false, sortOrder: 0, createdAt: now, updatedAt: now },
  { id: 'f2', title: 'F2 custom title', textContent: 'second favorite', isPinned: false, sortOrder: 0, createdAt: now - 1, updatedAt: now - 1 },
];
const APPS = [
  { id: 'app-one', name: 'AppOne', summary: 's1', category: '开发工具', wingetId: 'Vendor.One', downloadUrl: 'https://one.example/dl?x=1&y=2' },
  { id: 'app-two', name: 'AppTwo', summary: 's2', category: '开发工具', downloadUrl: 'https://two.example/' },
  { id: 'app-three', name: 'AppThree', summary: 's3', category: '浏览器与网络', wingetId: 'Vendor.Three' },
];
const RESP = {
  'app.init': { version: '0.0.0-test', platform: 'Windows', deviceId: 'dev-1', deviceName: 'TestPC', email: 't@example.com', isSignedIn: true, isOwner: false, syncServerUrl: 'https://s.example', catalogUrl: 'https://c.example/x.json', autoCapture: true },
  'clipboard.list': { items: ITEMS, favorites: FAVS },
  'apps.list': { apps: APPS },
  'auth.me': { email: 't@example.com', devices: [
    { deviceId: 'dev-1', deviceName: 'TestPC', platform: 'Windows', isCurrent: true },
    { deviceId: 'dev-2', deviceName: 'OtherPC', platform: 'Windows', isCurrent: false },
  ] },
};

// 注入每个页面：假宿主 + 报错收集 + 定位工具（只靠文字 / title / 版面，新旧两版都能用）
const INJECT = `(() => {
  const RESP = ${JSON.stringify(RESP)};
  window.__hostLog = []; window.__errors = [];
  const post = (s) => {
    const m = JSON.parse(s);
    window.__hostLog.push({ action: m.action, payload: m.payload });
    const data = Object.prototype.hasOwnProperty.call(RESP, m.action) ? RESP[m.action] : { ok: true, output: 'ok', message: 'ok' };
    setTimeout(() => window.__joshboxResolve && window.__joshboxResolve({ id: m.id, ok: true, data }), 5);
  };
  window.chrome = window.chrome || {};
  window.chrome.webview = { postMessage: post };
  window.ipc = { postMessage: (s) => window.chrome.webview.postMessage(s) };
  window.addEventListener('error', e => window.__errors.push('error: ' + e.message));
  window.addEventListener('unhandledrejection', e => window.__errors.push('unhandledrejection: ' + ((e.reason && e.reason.message) || e.reason)));
  window.confirm = () => true;
  const all = (sel) => [...document.querySelectorAll(sel)];
  window.__find = {
    clipCard: (mark) => all('#clip-list .clip-card').find(c => c.textContent.includes(mark)),
    favCard: (mark) => all('#fav-list .fav-card').find(c => c.textContent.includes(mark)),
    appCard: (name) => all('#apps-list .app-card').find(c => (c.querySelector('.app-name') || {}).textContent === name),
    btn: (root, label) => root && [...root.querySelectorAll('button')].find(b => b.textContent.trim() === label),
    btnTitle: (root, t) => root && root.querySelector('button[title="' + t + '"]'),
    toolCard: (name) => all('#win-tools-grid .tool-card').find(c => c.textContent.includes(name)),
    sideTool: (name) => all('#sb-frequent-list .nav-item').find(c => c.textContent.includes(name)),
    pill: (name) => all('#apps-filter-bar .pill').find(c => c.textContent.trim() === name),
    shown: (id) => { const e = document.getElementById(id); return !!e && !e.classList.contains('hidden'); },
  };
})();`;

// ---------- 用例 ----------
const F = '__find';
const copyMsg = (it, kind = it.kind) => ['clipboard.copy', { id: it.id, kind, title: it.title, textContent: it.textContent || '' }];
const T1 = ITEMS[0], T3 = ITEMS[1], U1 = ITEMS[2], SP = ITEMS[3], I1 = ITEMS[4], FL = ITEMS[5];
const SIDE = { src: `document.getElementById('nav-tools')` };
const GOTO_APPS = { click: `document.getElementById('nav-apps')`, expectPre: [['apps.list', { refresh: false }]] };
const GOTO_TOOLS = { click: `document.getElementById('nav-tools')`, expectPre: [] };
const OPEN_ACCOUNT = { click: `document.querySelector('.account-btn')`, expectPre: [['auth.me', {}]] };

const cases = [
  // 云剪贴板列表
  { name: '文字条目：点文字框 → 复制', click: `${F}.clipCard('T1MARK').querySelector('.text-box')`, expect: [copyMsg(T1)] },
  { name: '文字条目：点「复制」按钮', click: `${F}.btn(${F}.clipCard('T1MARK'), '复制')`, expect: [copyMsg(T1)] },
  { name: '文字条目：点「☆ 收藏」→ 新建常用调用句', click: `${F}.btn(${F}.clipCard('T1MARK'), '☆ 收藏')`, expect: [['clipboard.favoriteSave', { editingId: '', title: 'T1MARK plain text', textContent: 'T1MARK plain text', isPinned: false }]] },
  { name: '文字条目：点「★ 已收藏」→ 取消收藏', click: `${F}.btn(${F}.clipCard('call me one'), '★ 已收藏')`, expect: [['clipboard.favoriteDelete', { id: 'f1' }]] },
  { name: '文字条目：点「✎」→ 只开修改弹窗，不发消息', click: `${F}.btnTitle(${F}.clipCard('call me one'), '修改此条常用调用句')`, expect: [], post: `${F}.shown('fav-modal') && document.getElementById('fav-modal-title').textContent === '修改常用调用句'` },
  { name: '文字条目：点「删除」', click: `${F}.btnTitle(${F}.clipCard('T1MARK'), '删除')`, expect: [['clipboard.delete', { id: 't1' }]], post: `!${F}.clipCard('T1MARK')` },
  { name: '链接条目：点「在浏览器打开链接」', click: `${F}.btn(${F}.clipCard('URLMARK') || ${F}.clipCard('example.com'), '🌐 在浏览器打开链接')`, expect: [['system.openUrl', { url: U1.textContent }]] },
  { name: '特殊字符 id（& " < >）：点「复制」', click: `${F}.btn(${F}.clipCard('SPECIALMARK'), '复制')`, expect: [copyMsg(SP)] },
  { name: '特殊字符 id：点「删除」', click: `${F}.btnTitle(${F}.clipCard('SPECIALMARK'), '删除')`, expect: [['clipboard.delete', { id: SP.id }]] },
  { name: '图片条目：点缩略图 → 只开大图，不发消息', click: `${F}.clipCard('IMGMARK').querySelector('.thumb-box')`, expect: [], post: `${F}.shown('lightbox-modal') && document.getElementById('lb-title').textContent === 'IMGMARK.png'` },
  { name: '图片条目：点「复制图片」', click: `${F}.btn(${F}.clipCard('IMGMARK'), '复制图片')`, expect: [copyMsg(I1)] },
  { name: '图片条目：点「另存为」', click: `${F}.btn(${F}.clipCard('IMGMARK'), '另存为')`, expect: [['clipboard.save', { id: 'i1', title: 'IMGMARK.png' }]] },
  { name: '图片条目：点「删除」', click: `${F}.btnTitle(${F}.clipCard('IMGMARK'), '删除')`, expect: [['clipboard.delete', { id: 'i1' }]] },
  { name: '文件条目：点文件框 → 复制', click: `${F}.clipCard('FILEMARK').querySelector('.file-box')`, expect: [copyMsg(FL)] },
  { name: '文件条目：点「下载文件」', click: `${F}.btn(${F}.clipCard('FILEMARK'), '下载文件')`, expect: [copyMsg(FL)] },
  { name: '文件条目：点「另存为」', click: `${F}.btn(${F}.clipCard('FILEMARK'), '另存为')`, expect: [['clipboard.save', { id: 'fl1', title: 'FILEMARK.zip' }]] },
  { name: '文件条目：点「删除」', click: `${F}.btnTitle(${F}.clipCard('FILEMARK'), '删除')`, expect: [['clipboard.delete', { id: 'fl1' }]] },
  // 常用调用句
  { name: '调用句卡片：点正文 → 复制', click: `${F}.favCard('F2 custom title').querySelector('.fav-body')`, expect: [['clipboard.copy', { id: 'f2', kind: 'text', title: 'F2 custom title', textContent: 'second favorite' }]] },
  { name: '调用句卡片：点「✎ 修改」→ 只开弹窗，不复制', click: `${F}.btn(${F}.favCard('F2 custom title'), '✎ 修改')`, expect: [], post: `${F}.shown('fav-modal') && document.getElementById('fav-edit-content').value === 'second favorite'` },
  { name: '调用句卡片：点「🗑」→ 删除', click: `${F}.btnTitle(${F}.favCard('F2 custom title'), '移除此条调用句')`, expect: [['clipboard.favoriteDelete', { id: 'f2' }]], post: `!${F}.favCard('F2 custom title')` },
  { name: '调用句卡片：点底栏空白处 → 什么也不发（不触发整卡复制）', click: `${F}.favCard('F2 custom title').querySelector('.fav-foot .meta')`, expect: [] },
  // 软件库
  { name: '软件库：点分类标签 → 只过滤，不发消息', pre: [GOTO_APPS], click: `${F}.pill('浏览器与网络')`, expect: [], post: `!${F}.appCard('AppOne') && !!${F}.appCard('AppThree')` },
  { name: '软件库：点勾选框 → 只记选中，不发消息', pre: [GOTO_APPS], click: `${F}.appCard('AppOne').querySelector('input[type=checkbox]')`, expect: [], post: `document.getElementById('btn-batch-install').textContent === '一键安装已选 (1)' && ${F}.appCard('AppOne').querySelector('input[type=checkbox]').checked` },
  { name: '软件库：点「官网」', pre: [GOTO_APPS], click: `${F}.btn(${F}.appCard('AppOne'), '官网')`, expect: [['system.openUrl', { url: APPS[0].downloadUrl }]] },
  { name: '软件库：点「一键安装」', pre: [GOTO_APPS], click: `${F}.btn(${F}.appCard('AppOne'), '一键安装')`, expect: [['apps.install', { name: 'AppOne', wingetId: 'Vendor.One', downloadUrl: APPS[0].downloadUrl }]] },
  { name: '软件库：点「去下载」（无 winget）', pre: [GOTO_APPS], click: `${F}.btn(${F}.appCard('AppTwo'), '去下载')`, expect: [['apps.install', { name: 'AppTwo', wingetId: '', downloadUrl: 'https://two.example/' }]] },
  { name: '软件库：点软件名 → 什么也不发', pre: [GOTO_APPS], click: `${F}.appCard('AppOne').querySelector('.app-name')`, expect: [] },
  // 工具箱
  ...[['清理临时文件', 'win-temp-clean'], ['刷新 DNS 缓存', 'win-dns-flush'], ['系统与硬件概览', 'win-sys-info'], ['打开任务管理器', 'win-open-taskmgr'],
    ['系统环境变量', 'win-open-env'], ['编辑 Hosts 文件', 'win-open-hosts'], ['打开下载目录', 'win-open-downloads']].map(([n, id]) => (
    { name: `工具卡片：${n}`, pre: [GOTO_TOOLS], click: `${F}.toolCard('${n}')`, expect: [['winTool.run', { id }]] })),
  { name: '左侧工具入口：点「刷新 DNS 缓存」→ 切到工具箱并运行', click: `${F}.sideTool('刷新 DNS 缓存')`, expect: [['winTool.run', { id: 'win-dns-flush' }]], post: `document.getElementById('tab-tools').style.display === 'flex'` },
  { name: '左侧工具入口：点「清理临时文件」', click: `${F}.sideTool('清理临时文件')`, expect: [['winTool.run', { id: 'win-temp-clean' }]] },
  // 账号
  { name: '账号弹窗：点其他设备的「下线」', pre: [OPEN_ACCOUNT], click: `${F}.btn(document.getElementById('account-modal-body'), '下线')`, expect: [['auth.logout', { deviceId: 'dev-2' }], ['auth.me', {}]] },
  { name: '账号弹窗：点「退出登录」（静态按钮，对照）', pre: [OPEN_ACCOUNT], click: `${F}.btn(document.getElementById('account-modal-body'), '退出登录')`, expect: [['auth.logout', {}]] },
  // 没有处理器的地方：什么也不发
  { name: '空白点击：条目卡片里的设备说明文字', click: `${F}.clipCard('T1MARK').querySelector('.clip-head .meta')`, expect: [] },
  { name: '空白点击：条目类型标签', click: `${F}.clipCard('T1MARK').querySelector('.tag')`, expect: [] },
  { name: '空白点击：软件分类标题', pre: [GOTO_APPS], click: `document.querySelector('#apps-list .app-sec-title')`, expect: [] },
  { name: '空白点击：软件简介文字', pre: [GOTO_APPS], click: `${F}.appCard('AppOne').querySelector('.app-desc')`, expect: [] },
  { name: '空白点击：工具箱控制台', pre: [GOTO_TOOLS], click: `document.getElementById('tool-console')`, expect: [] },
  { name: '空白点击：账号弹窗里的设备名', pre: [OPEN_ACCOUNT], click: `document.querySelector('#account-modal-body .device-row .meta')`, expect: [] },
];

// ---------- 最小 DevTools 协议客户端 ----------
class Cdp {
  constructor(url) { this.id = 0; this.pending = new Map(); this.listeners = []; this.ws = new WebSocket(url); this.opened = new Promise((res, rej) => { this.ws.onopen = res; this.ws.onerror = rej; });
    this.ws.onmessage = (ev) => { const m = JSON.parse(ev.data); if (m.id && this.pending.has(m.id)) { const { res, rej } = this.pending.get(m.id); this.pending.delete(m.id); m.error ? rej(new Error(JSON.stringify(m.error))) : res(m.result); } else if (m.method) this.listeners.forEach(l => l(m)); }; }
  send(method, params = {}) { const id = ++this.id; this.ws.send(JSON.stringify({ id, method, params })); return new Promise((res, rej) => this.pending.set(id, { res, rej })); }
  on(fn) { this.listeners.push(fn); }
}
const sleep = (ms) => new Promise(r => setTimeout(r, ms));

async function launchChrome() {
  if (!fs.existsSync(CHROME)) { console.error(`找不到 Chrome：${CHROME}`); process.exit(2); }
  const profile = path.join(work, 'profile');
  const child = spawn('nice', ['-n', '10', CHROME, '--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
    '--no-first-run', '--no-default-browser-check', '--disable-gpu', '--disable-extensions', '--window-size=1280,900', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  const wsUrl = await new Promise((res, rej) => {
    let buf = '';
    const t = setTimeout(() => rej(new Error('等 Chrome 启动超时')), 60000);
    child.stderr.on('data', (d) => { buf += d; const m = buf.match(/DevTools listening on (ws:\/\/\S+)/); if (m) { clearTimeout(t); res(m[1]); } });
    child.on('exit', (c) => rej(new Error('Chrome 提前退出 ' + c)));
  });
  return { child, port: new URL(wsUrl).port };
}

async function main() {
  const { child, port } = await launchChrome();
  const results = [];
  try {
    let targets = [];
    for (let i = 0; i < 30 && !targets.length; i++) { targets = (await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()).filter(t => t.type === 'page'); if (!targets.length) await sleep(200); }
    const cdp = new Cdp(targets[0].webSocketDebuggerUrl);
    await cdp.opened;
    const protocolErrors = [];
    cdp.on((m) => { if (m.method === 'Runtime.exceptionThrown') protocolErrors.push(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text); });
    await cdp.send('Page.enable'); await cdp.send('Runtime.enable');
    await cdp.send('Emulation.setDeviceMetricsOverride', { width: 1280, height: 900, deviceScaleFactor: 1, mobile: false });
    await cdp.send('Page.addScriptToEvaluateOnNewDocument', { source: INJECT });

    const ev = async (expr) => {
      const r = await cdp.send('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true });
      if (r.exceptionDetails) throw new Error('页面求值失败: ' + (r.exceptionDetails.exception?.description || r.exceptionDetails.text) + '\n  表达式: ' + expr);
      return r.result.value;
    };
    const load = async () => {
      await ev(`try { localStorage.clear(); } catch {} true`).catch(() => {});
      const loaded = new Promise(res => { const l = (m) => { if (m.method === 'Page.loadEventFired') { cdp.listeners = cdp.listeners.filter(x => x !== l); res(); } }; cdp.on(l); });
      await cdp.send('Page.navigate', { url: PAGE_URL });
      await loaded;
      for (let i = 0; i < 50; i++) {
        if (await ev(`window.__hostLog.some(m => m.action === 'clipboard.list') && !!document.querySelector('#clip-list .clip-card')`)) break;
        await sleep(100);
      }
      await sleep(150);
      await ev(`window.__hostLog.length = 0; true`);
    };
    const clickAt = async (locator) => {
      const pt = await ev(`(() => { const el = (${locator}); if (!el) return { err: '找不到元素' };
        el.scrollIntoView({ block: 'center', inline: 'center' });
        const b = el.getBoundingClientRect(); const x = b.left + b.width / 2, y = b.top + b.height / 2;
        if (b.width === 0 || b.height === 0) return { err: '元素不可见' };
        const top = document.elementFromPoint(x, y);
        if (!(top === el || el.contains(top))) return { err: '被别的元素挡住: ' + (top && top.outerHTML.slice(0, 80)) };
        return { x, y }; })()`);
      if (pt.err) throw new Error(pt.err);
      await cdp.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: pt.x, y: pt.y });
      await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: pt.x, y: pt.y, button: 'left', clickCount: 1 });
      await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: pt.x, y: pt.y, button: 'left', clickCount: 1 });
      await sleep(250);
    };
    const normalize = (list) => list.map(m => Array.isArray(m) ? { action: m[0], payload: m[1] } : m);

    for (const c of cases) {
      const row = { name: c.name, ok: false, detail: '' };
      try {
        protocolErrors.length = 0;
        await load();
        for (const step of c.pre || []) {
          await clickAt(step.click);
          const got = await ev(`JSON.stringify(window.__hostLog)`);
          if (JSON.stringify(JSON.parse(got)) !== JSON.stringify(normalize(step.expectPre))) throw new Error(`前置步骤发出的消息不对: ${got}`);
          await ev(`window.__hostLog.length = 0; true`);
        }
        await clickAt(c.click);
        const got = JSON.parse(await ev(`JSON.stringify(window.__hostLog)`));
        const want = normalize(c.expect);
        const errs = [...(await ev(`window.__errors`)), ...protocolErrors];
        const problems = [];
        if (JSON.stringify(got) !== JSON.stringify(want)) problems.push(`消息不符\n    期望: ${JSON.stringify(want)}\n    实际: ${JSON.stringify(got)}`);
        if (c.post && !(await ev(c.post))) problems.push(`点击后的界面状态不符: ${c.post}`);
        if (errs.length) problems.push(`页面报错: ${errs.join(' | ')}`);
        row.ok = problems.length === 0; row.detail = problems.join('\n  ');
      } catch (e) { row.detail = e.message; }
      results.push(row);
      if (VERBOSE || !row.ok) console.log(`${row.ok ? '通过' : '失败'}  ${row.name}${row.detail ? '\n  ' + row.detail : ''}`);
    }
  } finally {
    child.kill('SIGKILL');
    await sleep(300);
    fs.rmSync(work, { recursive: true, force: true });
  }
  const pass = results.filter(r => r.ok).length;
  console.log(`\n被测：${label}\n用例 ${results.length} 条：通过 ${pass}，失败 ${results.length - pass}`);
  process.exit(pass === results.length ? 0 : 1);
}
main().catch(e => { console.error('脚本出错：', e.message); try { fs.rmSync(work, { recursive: true, force: true }); } catch {} process.exit(2); });
