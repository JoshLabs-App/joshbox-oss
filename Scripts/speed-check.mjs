#!/usr/bin/env node
// 每晚速度体检（JOSHUA 2026-12-04）：由 ~/bin/speed-nightly.mjs 调用；只读线上正式站。
// stdout 最后一行：{"items":[{"name","ms","limit"}]}。公用测法见 ~/bin/speed-lib.mjs。
import { homedir } from 'node:os';
const { run } = await import(`${homedir()}/bin/speed-lib.mjs`);
await run(async t => {
  // 原生 Mac 应用：测它依赖的线上底座（目录与同步）
  await t.api('同步底座响应', 'https://joshbox-sync.example.com/', { limit: 500 });
  await t.api('反馈组件加载', 'https://feedback.joshlabs.app/widget.js', { limit: 500 });
});
