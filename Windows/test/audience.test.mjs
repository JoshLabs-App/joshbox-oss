// Windows 薄壳可见性：直接从 ui.html 抽出 isAudienceVisible，跑未登录 / 普通账号 / 主人账号三种情况。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const html = readFileSync(new URL('../src/ui.html', import.meta.url), 'utf8');
const src = html.match(/function isAudienceVisible\(item\) \{[\s\S]*?\n\}/)[0];
const apps = JSON.parse(readFileSync(new URL('../src/apps-win.json', import.meta.url), 'utf8')).apps;
const items = [
  ...apps,
  { id: 'owner-only', audience: 'owner' },
  { id: 'retired-one', audience: 'retired' },
  { id: 'unknown-one', audience: 'family' },
];

function visibleFor(app) {
  const state = { app };
  const isAudienceVisible = new Function('state', `${src}; return isAudienceVisible;`)(state);
  return items.filter(isAudienceVisible).map((a) => a.id);
}

const publicIds = apps.filter((a) => !a.audience || a.audience === 'public').map((a) => a.id);

test('未登录只看到通用条目', () => {
  const ids = visibleFor({ isSignedIn: false, isOwner: false });
  console.log('[audience:win] 未登录', ids.length, '条');
  assert.deepEqual(ids, publicIds);
});

test('普通账号只看到通用条目', () => {
  assert.deepEqual(visibleFor({ isSignedIn: true, isOwner: false, email: 'someone@example.com' }), publicIds);
});

test('主人账号多看到 owner（未知取值按 owner），下架的仍不显示', () => {
  const ids = visibleFor({ isSignedIn: true, isOwner: true });
  console.log('[audience:win] 主人', ids.length, '条');
  assert.deepEqual(ids, [...publicIds, 'owner-only', 'unknown-one']);
});

test('isOwner 残留但已退出时不显示专用条目', () => {
  assert.deepEqual(visibleFor({ isSignedIn: false, isOwner: true }), publicIds);
});

test('Windows 推荐清单不含已下架 GoodPro', () => {
  assert.ok(!apps.some((a) => a.id === 'jl-goodpro'));
});
