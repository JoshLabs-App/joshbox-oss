// Windows 设置弹窗「改进建议」入口测试（JoshLabsFeedback O-002）：
// 直接从 Windows/src/ui.html 抽取 buildFeedbackUrl / openFeedbackForm 与设置区块验证同源接口、参数与文案。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const html = readFileSync(new URL('../src/ui.html', import.meta.url), 'utf8');
const buildFnSrc = html.match(/function buildFeedbackUrl\(version\) \{[\s\S]*?\n\}/)?.[0];
const openFnSrc = html.match(/function openFeedbackForm\(\) \{[\s\S]*?\n\}/)?.[0];

test('ui.html 设置弹窗包含同源改进建议文案与入口按钮且不含 Emoji', () => {
  const modalMatch = html.match(/<div class="modal-mask hidden" id="settings-modal"[\s\S]*?<!-- Image Lightbox -->/);
  assert.ok(modalMatch, '未找到 settings-modal');
  const feedbackBlock = modalMatch[0].match(/<div class="field" id="set-feedback-field"[\s\S]*?<\/div>\s*<\/div>/);
  assert.ok(feedbackBlock, '未找到 set-feedback-field');
  assert.ok(feedbackBlock[0].includes('<label>改进建议</label>'));
  assert.ok(feedbackBlock[0].includes('哪里不好用、想要什么功能，写给我们（可附截图）'));
  assert.ok(feedbackBlock[0].includes('onclick="openFeedbackForm()"'));
  assert.ok(feedbackBlock[0].includes('>写建议</button>'));
  assert.ok(!/[\u{1F300}-\u{1FAFF}\u2600-\u27BF]/u.test(feedbackBlock[0]), '改进建议区块不得包含 Emoji');
});

test('buildFeedbackUrl 复用 feedback.joshlabs.app 同源接口并带 windows 平台参数', () => {
  assert.ok(buildFnSrc, '未找到 buildFeedbackUrl');
  const buildFeedbackUrl = new Function(`${buildFnSrc}; return buildFeedbackUrl;`)();
  const url = buildFeedbackUrl('0.3.3');
  console.log('[feedback:win] url =', url);
  assert.equal(url, 'https://feedback.joshlabs.app/?app=joshbox&v=0.3.3&p=windows&r=settings');

  const parsed = new URL(buildFeedbackUrl(''));
  assert.equal(parsed.origin, 'https://feedback.joshlabs.app');
  assert.equal(parsed.pathname, '/');
  assert.equal(parsed.searchParams.get('app'), 'joshbox');
  assert.equal(parsed.searchParams.get('v'), '');
  assert.equal(parsed.searchParams.get('p'), 'windows');
  assert.equal(parsed.searchParams.get('r'), 'settings');
});

test('openFeedbackForm 通过 system.openUrl 透传带版本号的反馈链接', async () => {
  assert.ok(buildFnSrc && openFnSrc, '未找到 openFeedbackForm');
  const calls = [];
  const banners = [];
  const state = { app: { version: '0.3.3' } };
  const ipcCall = (action, payload) => {
    calls.push({ action, payload });
    return Promise.resolve({ ok: true });
  };
  const showBanner = (kind, msg) => banners.push({ kind, msg });
  const openFeedbackForm = new Function(
    'state',
    'ipcCall',
    'showBanner',
    `${buildFnSrc}\n${openFnSrc}\nreturn openFeedbackForm;`,
  )(state, ipcCall, showBanner);

  await openFeedbackForm();
  assert.deepEqual(calls, [
    {
      action: 'system.openUrl',
      payload: { url: 'https://feedback.joshlabs.app/?app=joshbox&v=0.3.3&p=windows&r=settings' },
    },
  ]);
  assert.deepEqual(banners, []);
});
