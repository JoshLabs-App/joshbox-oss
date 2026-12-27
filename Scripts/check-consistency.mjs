#!/usr/bin/env node
/**
 * 发版一致性检查：版本号 5 处、官方公钥 3 处、主人邮箱哈希 2 处必须各自相同。
 * 抓不到一律算失败（不把「读不到」当成「一致」）。只读，不改任何文件。
 *
 * 用法：node Scripts/check-consistency.mjs [仓库根目录]
 */
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(process.argv[2] || join(dirname(fileURLToPath(import.meta.url)), '..'));

function read(rel) {
  const p = join(root, rel);
  return existsSync(p) ? readFileSync(p, 'utf8') : null;
}
const first = (text, re) => (text == null ? null : (text.match(re)?.[1] ?? null));

// 每项：[位置, 取值函数]；取值返回字符串或字符串数组，null 表示读不到
const groups = [
  {
    name: '版本号',
    items: [
      ['Scripts/build_app.sh', (t) => first(t, /^VER="([^"]+)"/m)],
      ['Scripts/release_joshlabs.sh', (t) => first(t, /^VER="([^"]+)"/m)],
      ['Windows/Cargo.toml', (t) => first(t, /\[package\][^[]*?^version\s*=\s*"([^"]+)"/ms)],
      ['Windows/Cargo.lock', (t) => first(t, /\[\[package\]\]\s*\nname = "joshbox-windows"\s*\nversion = "([^"]+)"/)],
      ['Windows/src/ui.html', (t) => first(t, /action === 'app\.init'[\s\S]*?\bversion:\s*'([^']+)'/)],
    ],
  },
  {
    name: '官方公钥',
    items: [
      ['Sources/JoshBox/Services/CatalogSignatureVerifier.swift', (t) => first(t, /officialCatalogPublicKeyHex = "([0-9a-f]{64})"/)],
      ['Windows/src/updater.rs', (t) => first(t, /OFFICIAL_PUBKEY: &str = "([0-9a-f]{64})"/)],
      ['Scripts/catalog_pubkey.txt', (t) => (t == null ? null : (/^[0-9a-f]{64}$/.test(t.trim()) ? t.trim() : null))],
    ],
  },
  {
    name: '主人邮箱哈希',
    items: [
      ['Sources/JoshBoxAudience/ToolAudience.swift', (t) => {
        const block = first(t, /ownerEmailSHA256[^=]*=\s*\[([^\]]*)\]/);
        const hs = block == null ? [] : [...block.matchAll(/"([0-9a-f]{64})"/g)].map((m) => m[1]);
        return hs.length ? hs.sort().join(',') : null;
      }],
      ['Windows/src/owner.rs', (t) => {
        const block = first(t, /OWNER_EMAIL_SHA256[^=]*=\s*&\[([^\]]*)\]/);
        const hs = block == null ? [] : [...block.matchAll(/"([0-9a-f]{64})"/g)].map((m) => m[1]);
        return hs.length ? hs.sort().join(',') : null;
      }],
    ],
  },
];

let bad = 0;
for (const g of groups) {
  const got = g.items.map(([rel, fn]) => [rel, fn(read(rel))]);
  const missing = got.filter(([, v]) => v == null);
  const distinct = new Set(got.filter(([, v]) => v != null).map(([, v]) => v));
  if (missing.length === 0 && distinct.size === 1) {
    console.log(`通过：${g.name} ${got.length} 处一致（${[...distinct][0].slice(0, 16)}${[...distinct][0].length > 16 ? '…' : ''}）`);
    continue;
  }
  bad += 1;
  console.error(`失败：${g.name}不一致或读不到：`);
  for (const [rel, v] of got) console.error(`  ${rel}: ${v == null ? '<读不到>' : v}`);
}
if (bad) {
  console.error(`一致性检查失败：${bad} 组有问题。发版前必须逐处改齐。`);
  process.exit(1);
}
