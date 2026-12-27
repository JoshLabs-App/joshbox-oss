// H4 回归测试：Windows 界面不得把数据拼进内联事件代码字符串（体检 2026-12-23 高危第 4 条）。
// 做法：从 Windows/src/ui.html 抽取真实的渲染函数，在 node:vm 里渲染带注入样本的数据，
// 再像浏览器一样解析每个元素的事件属性（先还原 HTML 转义、再当脚本执行）或走事件委托分发，
// 断言注入代码没有执行、数据原样到达处理函数。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const html = readFileSync(new URL('../src/ui.html', import.meta.url), 'utf8');

function extractFn(name) {
  const re = new RegExp(`(?:async )?function ${name}\\(`);
  const m = re.exec(html);
  assert.ok(m, `ui.html 中找不到函数 ${name}`);
  const end = html.indexOf('\n}\n', m.index);
  assert.ok(end > 0, `函数 ${name} 没有找到结尾`);
  return html.slice(m.index, end + 2);
}

// 报告里的样本：符合 ^https?://\S+$，里面带单引号闭合
const URL_PAYLOAD = "https://a.b/'});globalThis.PWNED=1;({x:'";
const ID_PAYLOAD = "x');globalThis.PWNED=1;('";

// 浏览器解析属性值时一次性还原字符引用
function decodeAttr(s) {
  return s.replace(/&(amp|lt|gt|quot|#39);/g, (_, k) => ({ amp: '&', lt: '<', gt: '>', quot: '"', '#39': "'" }[k]));
}

function parseElements(markup) {
  const els = [];
  for (const m of markup.matchAll(/<(\w+)((?:\s+[\w-]+(?:="[^"]*")?)*)\s*\/?>/g)) {
    const attrs = {};
    for (const a of m[2].matchAll(/([\w-]+)(?:="([^"]*)")?/g)) attrs[a[1]] = decodeAttr(a[2] ?? '');
    els.push({ tag: m[1], attrs });
  }
  return els;
}

function makeSandbox(extraState = {}) {
  const calls = [];
  const rec = (name) => (...args) => { calls.push([name, ...args]); };
  const containers = {};
  const container = (id) => (containers[id] ??= { id, innerHTML: '', classList: { add() {}, remove() {}, contains: () => false }, value: '', textContent: '' });
  const ctx = {
    calls,
    containers,
    console,
    document: { getElementById: container },
    state: {
      app: { deviceId: 'dev', isSignedIn: false },
      items: [], favorites: [], apps: [], filter: 'all', appsCategory: '全部', appsSearch: '',
      selectedAppIds: new Set(), installingApps: false, recentlyCopiedId: null, devices: [],
      ...extraState,
    },
    MAX_RECENT_ITEMS: 20,
    APP_CATEGORY_ORDER: [],
    ipcCall: (action, payload) => { calls.push(['ipcCall', action, payload]); return Promise.resolve({}); },
    showBanner: rec('showBanner'),
    blobStreamUrl: (id) => `joshbox://localhost/blob/${encodeURIComponent(id)}`,
    loadImagePreview: () => {},
    fmtBytes: (n) => `${n}B`,
    fmtRel: () => '刚刚',
    findMatchingFavorite: () => null,
    isAudienceVisible: () => true,
    visibleApps: () => ctx.state.apps,
  };
  // 其余动作函数用记录器代替，只验证「被谁、带什么参数调用」
  for (const n of ['copyItem', 'copyFavorite', 'openFavoriteModal', 'deleteFavorite', 'toggleFavoriteForItem',
    'saveItem', 'deleteItem', 'openLightbox', 'setAppsCategory', 'toggleSelectApp', 'installSingleApp',
    'runWinTool', 'switchTab', 'doLogoutDevice', 'renderAppsListOnly', 'renderAppsUI']) ctx[n] = rec(n);
  vm.createContext(ctx);
  load(ctx, 'esc'); // 用 ui.html 里真正的转义函数
  return ctx;
}

function load(ctx, ...names) {
  for (const n of names) vm.runInContext(extractFn(n), ctx);
}

// 模拟「用户点了页面上每一个带处理器的元素」
function clickEverything(ctx, markup) {
  for (const el of parseElements(markup)) {
    for (const [k, code] of Object.entries(el.attrs)) {
      if (/^on[a-z]+$/.test(k)) {
        try { vm.runInContext(code, ctx); } catch { /* 语法被破坏也算没执行 */ }
      }
    }
    if (el.attrs['data-act']) {
      const evt = el.attrs['data-evt'] || 'click';
      vm.runInContext('dispatchUiAction', ctx)({ dataset: { act: el.attrs['data-act'], arg: el.attrs['data-arg'], evt } }, evt);
    }
  }
}

// 修复前 ui.html 里还没有分发函数：此时只加载存在的，让测试在旧代码上红在「注入被执行」而不是红在「找不到函数」
const loadDispatch = (ctx) => {
  const table = html.match(/const UI_ACTIONS = \{[\s\S]*?\n\};/)?.[0];
  if (table) vm.runInContext(table, ctx);
  for (const n of ['openHttpUrl', 'dispatchUiAction', 'openItemUrl', 'openAppSite']) {
    if (new RegExp(`function ${n}\\(`).test(html)) load(ctx, n);
  }
};
const hasCall = (ctx, ...call) => ctx.calls.some(c => JSON.stringify(c) === JSON.stringify(call));

test('H4-1 ui.html:1419 剪贴板「在浏览器打开链接」：注入样本不得执行，链接原样交给 system.openUrl', () => {
  const ctx = makeSandbox({ items: [{ id: 'i1', kind: 'text', title: 't', textContent: URL_PAYLOAD, deviceId: 'dev', deviceName: 'PC', createdAt: 0, sizeBytes: 1 }] });
  load(ctx, 'renderClipboardList');
  loadDispatch(ctx);
  vm.runInContext('renderClipboardList()', ctx);
  clickEverything(ctx, ctx.containers['clip-list'].innerHTML);
  assert.equal(vm.runInContext('globalThis.PWNED', ctx), undefined, '注入代码被执行了');
  assert.ok(hasCall(ctx, 'ipcCall', 'system.openUrl', { url: URL_PAYLOAD }), '点击后应把原样链接交给 system.openUrl');
});

test('H4-2 ui.html:884 软件清单勾选框：带注入的软件 id 不得执行，id 原样到达 toggleSelectApp', () => {
  const app = { id: ID_PAYLOAD, name: 'n', summary: 's', category: '开发工具', wingetId: 'A.B', downloadUrl: 'https://ok.example/' };
  const ctx = makeSandbox({ apps: [app] });
  load(ctx, 'renderAppsListOnly');
  loadDispatch(ctx);
  vm.runInContext('renderAppsListOnly()', ctx);
  clickEverything(ctx, ctx.containers['apps-list'].innerHTML);
  assert.equal(vm.runInContext('globalThis.PWNED', ctx), undefined, '注入代码被执行了');
  assert.ok(hasCall(ctx, 'toggleSelectApp', ID_PAYLOAD), '勾选应带着原样 id 调用 toggleSelectApp');
  assert.ok(hasCall(ctx, 'installSingleApp', ID_PAYLOAD), '安装按钮应带着原样 id 调用 installSingleApp');
});

test('H4-3 ui.html:893 软件清单「官网」按钮：线上清单里的注入网址不得执行，网址原样交给 system.openUrl', () => {
  const app = { id: 'a1', name: 'n', summary: 's', category: '开发工具', wingetId: 'A.B', downloadUrl: URL_PAYLOAD };
  const ctx = makeSandbox({ apps: [app] });
  load(ctx, 'renderAppsListOnly');
  loadDispatch(ctx);
  vm.runInContext('renderAppsListOnly()', ctx);
  clickEverything(ctx, ctx.containers['apps-list'].innerHTML);
  assert.equal(vm.runInContext('globalThis.PWNED', ctx), undefined, '注入代码被执行了');
  assert.ok(hasCall(ctx, 'ipcCall', 'system.openUrl', { url: URL_PAYLOAD }), '官网按钮应把原样网址交给 system.openUrl');
});

test('H4-4 事件委托只认白名单动作，且打开链接只放行 http/https', () => {
  const ctx = makeSandbox({
    items: [{ id: 'i1', kind: 'text', textContent: 'javascript:alert(1)' }],
    apps: [{ id: 'a1', downloadUrl: 'file:///C:/Windows/System32/calc.exe' }],
  });
  loadDispatch(ctx);
  const d = vm.runInContext('dispatchUiAction', ctx);
  for (const act of ['__proto__', 'constructor', 'toString', 'ipcCall', 'eval']) d({ dataset: { act, arg: 'x' } }, 'click');
  d({ dataset: { act: 'openItemUrl', arg: 'i1' } }, 'click');
  d({ dataset: { act: 'openAppSite', arg: 'a1' } }, 'click');
  assert.equal(ctx.calls.filter(c => c[0] === 'ipcCall').length, 0, '非白名单动作或非 http(s) 链接不得触发 ipcCall');
});

test('H4-5 整个 ui.html 不再有任何「在内联事件代码里拼变量」的写法', () => {
  const offenders = [];
  html.split('\n').forEach((line, i) => {
    for (const m of line.matchAll(/\bon[a-z]+\s*=\s*(?:"([^"]*)"|'([^']*)')/g)) {
      const code = m[1] ?? m[2];
      if (/\$\{|'\s*\+|\+\s*'|"\s*\+|\+\s*"/.test(code)) offenders.push(`${i + 1}: ${code}`);
    }
    if (/\.setAttribute\(\s*['"]on/.test(line)) offenders.push(`${i + 1}: setAttribute(on…)`);
  });
  assert.deepEqual(offenders, []);
});

// ---- config.save 的界面侧：改同步服务器地址必须 https + 用户确认 ----
async function runSaveSettings({ typed, current, confirmAnswer }) {
  const ctx = makeSandbox({ app: { syncServerUrl: current } });
  ctx.document.getElementById = (id) => (id === 'set-sync-url' ? { value: typed } : ctx.containers[id] ?? { classList: { add() {}, remove() {} } });
  ctx.closeModal = () => {};
  ctx.confirmPrompts = [];
  ctx.confirm = (msg) => { ctx.confirmPrompts.push(msg); return confirmAnswer; };
  load(ctx, 'saveSettings');
  await vm.runInContext('saveSettings()', ctx);
  return ctx;
}

test('saveSettings：地址没改就不弹确认，也不把地址发给 config.save', async () => {
  const ctx = await runSaveSettings({ typed: 'https://s.example', current: 'https://s.example', confirmAnswer: false });
  assert.equal(ctx.confirmPrompts.length, 0);
  assert.ok(hasCall(ctx, 'ipcCall', 'config.save', {}));
});

test('saveSettings：改成非 https 地址直接拦下，不弹确认也不保存', async () => {
  const ctx = await runSaveSettings({ typed: 'http://evil.example', current: 'https://s.example', confirmAnswer: true });
  assert.equal(ctx.calls.filter(c => c[0] === 'ipcCall').length, 0);
  assert.ok(ctx.calls.some(c => c[0] === 'showBanner' && c[1] === 'err'));
});

test('saveSettings：改 https 新地址要先确认，点取消不保存，点确定才带确认标记保存', async () => {
  const no = await runSaveSettings({ typed: 'https://new.example', current: 'https://s.example', confirmAnswer: false });
  assert.equal(no.confirmPrompts.length, 1);
  assert.ok(no.confirmPrompts[0].includes('https://new.example'));
  assert.equal(no.calls.filter(c => c[0] === 'ipcCall').length, 0);
  const yes = await runSaveSettings({ typed: 'https://new.example', current: 'https://s.example', confirmAnswer: true });
  assert.ok(hasCall(yes, 'ipcCall', 'config.save', { syncServerUrl: 'https://new.example', confirmUrlChange: true }));
});
