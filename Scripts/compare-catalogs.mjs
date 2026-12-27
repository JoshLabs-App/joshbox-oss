#!/usr/bin/env node
// 发版前「新旧清单逐条对比」：把线上现行 catalog.json 与本次打出的 dist/catalog.json 逐条比，
// 出现「声明之外」的任何变化就以非 0 退出。零第三方依赖，只读两份文件，不联网、不改任何东西。
//
// 用法：
//   node Scripts/compare-catalogs.mjs <旧清单.json> <新清单.json> [声明选项...]
// 声明选项（可重复，也可用 --allow 文件.json 一次给全；两种可混用）：
//   --version <id>=<旧版本>:<新版本>   允许这个 id 的版本从旧变成新（必须恰好是这一对）
//   --add <id>                         允许新增这个 id
//   --remove <id>                      允许这个 id 消失
//   --host <旧版本>:<新版本>           主程序（latestHost.version）必须恰好是这一对；不声明则必须不变
//   --allow <文件.json>                {"versions":{"id":["旧","新"]},"add":["id"],"remove":["id"],"host":["旧","新"]}
// 退出码：0 通过；1 有声明之外的变化（或声明了却没发生）；2 用法或文件错误。
//
// 判定：
//   失败：条目多出/少了（未声明）、版本变了（未声明或与声明不符）、audience（给谁看，缺省按 public）变了、
//         kind/runtime 变了、下载地址的域名或目录前缀变了、homepage/source 等其它内容字段变了（同版本时）、
//         同一个 id 出现两次、主程序字段与声明不符、顶层 schemaVersion/publicKey/name 变了、声明了却没发生。
//   不算失败，单独列出：只有 sha256 / sizeBytes / 包文件名变的条目；updatedAt、signature、主程序 sha256。
import { readFileSync } from 'node:fs';

const HASH_FIELDS = new Set(['sha256', 'sizeBytes']);
const GUARDED = ['version', 'audience', 'kind', 'runtime'];
const URL_FIELDS = ['downloadURL'];
const HOST_URL_FIELDS = ['macDownloadURL', 'winDownloadURL', 'macAppZipURL'];
const HOST_HASH_FIELDS = new Set(['macSha256', 'winSha256']);

function usage(msg) {
  if (msg) console.error(`错误：${msg}`);
  console.error('用法：node Scripts/compare-catalogs.mjs <旧清单.json> <新清单.json> [--version id=旧:新] [--add id] [--remove id] [--host 旧:新] [--allow 声明.json]');
  process.exit(2);
}

function parsePair(s, what) {
  const m = /^([^:]+):([^:]+)$/.exec(s || '');
  if (!m) usage(`${what} 需要「旧:新」格式，收到 ${JSON.stringify(s)}`);
  return [m[1], m[2]];
}

function parseArgs(argv) {
  const files = [];
  const decl = { versions: {}, add: new Set(), remove: new Set(), host: null };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const next = () => { if (i + 1 >= argv.length) usage(`${a} 缺参数`); return argv[++i]; };
    if (a === '--version') {
      const v = next();
      const eq = v.indexOf('=');
      if (eq < 1) usage('--version 需要 id=旧:新');
      decl.versions[v.slice(0, eq)] = parsePair(v.slice(eq + 1), '--version');
    } else if (a === '--add') decl.add.add(next());
    else if (a === '--remove') decl.remove.add(next());
    else if (a === '--host') decl.host = parsePair(next(), '--host');
    else if (a === '--allow') {
      let j;
      try { j = JSON.parse(readFileSync(next(), 'utf8')); } catch (e) { usage(`读不了声明文件：${e.message}`); }
      for (const [id, p] of Object.entries(j.versions || {})) decl.versions[id] = p;
      for (const id of j.add || []) decl.add.add(id);
      for (const id of j.remove || []) decl.remove.add(id);
      if (j.host) decl.host = j.host;
    } else if (a.startsWith('--')) usage(`不认识的选项 ${a}`);
    else files.push(a);
  }
  if (files.length !== 2) usage('需要且只需要两个清单文件（旧、新）');
  return { files, decl };
}

function load(path) {
  let c;
  try { c = JSON.parse(readFileSync(path, 'utf8')); } catch (e) { usage(`读不了清单 ${path}：${e.message}`); }
  if (!c || !Array.isArray(c.tools)) usage(`${path} 不是清单（缺 tools 数组）`);
  return c;
}

// 地址拆成「域名 + 目录前缀」和文件名；文件名里带版本号，允许变
function splitUrl(u) {
  try {
    const x = new URL(u);
    const i = x.pathname.lastIndexOf('/');
    return { prefix: `${x.protocol}//${x.host}${x.pathname.slice(0, i + 1)}`, file: x.pathname.slice(i + 1) };
  } catch {
    return { prefix: String(u), file: '' };
  }
}

const aud = (t) => t.audience ?? 'public';
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

function compare(oldC, newC, decl) {
  const fails = [];
  const hashOnly = [];
  const notes = [];
  const rows = [];

  for (const k of ['schemaVersion', 'publicKey', 'name']) {
    if (!same(oldC[k], newC[k])) fails.push(`顶层 ${k} 变了：${JSON.stringify(oldC[k])} → ${JSON.stringify(newC[k])}`);
  }
  for (const k of ['updatedAt', 'signature']) {
    if (!same(oldC[k], newC[k])) notes.push(`顶层 ${k} 变了（正常，每次打包都会变）`);
  }

  const index = (c, label) => {
    const m = new Map();
    for (const t of c.tools) {
      if (m.has(t.id)) fails.push(`${label}清单里 id「${t.id}」出现了不止一次`);
      m.set(t.id, t);
    }
    return m;
  };
  const oldM = index(oldC, '旧');
  const newM = index(newC, '新');
  const ids = [...new Set([...oldM.keys(), ...newM.keys()])].sort();

  const oldPrefixes = new Set(oldC.tools.filter((t) => t.downloadURL).map((t) => splitUrl(t.downloadURL).prefix));
  const usedVersionDecl = new Set();
  const usedAdd = new Set();
  const usedRemove = new Set();

  for (const id of ids) {
    const o = oldM.get(id);
    const n = newM.get(id);
    if (!o) {
      const ok = decl.add.has(id);
      if (ok) usedAdd.add(id);
      else fails.push(`多出未声明的条目：${id}（${n.version}）`);
      if (n.downloadURL && oldPrefixes.size && !oldPrefixes.has(splitUrl(n.downloadURL).prefix)) {
        fails.push(`新增条目 ${id} 的下载地址前缀不在旧清单的范围内：${splitUrl(n.downloadURL).prefix}`);
      }
      rows.push([id, '—', n.version, ok ? '新增（已声明）' : '新增（未声明）', `${n.kind}/${n.runtime}，${aud(n)}`]);
      continue;
    }
    if (!n) {
      const ok = decl.remove.has(id);
      if (ok) usedRemove.add(id);
      else fails.push(`少了未声明的条目：${id}（${o.version}）`);
      rows.push([id, o.version, '—', ok ? '消失（已声明）' : '消失（未声明）', `${o.kind}/${o.runtime}，${aud(o)}`]);
      continue;
    }

    const problems = [];
    const declared = decl.versions[id];
    let verState = '不变';
    if (o.version !== n.version) {
      if (declared && declared[0] === o.version && declared[1] === n.version) {
        usedVersionDecl.add(id);
        verState = '版本变（已声明）';
      } else {
        verState = '版本变（未声明）';
        problems.push(`${id} 版本变了：${o.version} → ${n.version}${declared ? `（声明的是 ${declared[0]} → ${declared[1]}）` : '（未声明）'}`);
      }
    } else if (declared) {
      problems.push(`${id} 声明了版本 ${declared[0]} → ${declared[1]}，实际没变（${o.version}）`);
    }
    for (const f of GUARDED.filter((x) => x !== 'version')) {
      const a = f === 'audience' ? aud(o) : o[f];
      const b = f === 'audience' ? aud(n) : n[f];
      if (a !== b) problems.push(`${id} ${f === 'audience' ? '给谁看(audience)' : f} 变了：${a} → ${b}`);
    }
    for (const f of URL_FIELDS) {
      if (o[f] === undefined && n[f] === undefined) continue;
      const a = splitUrl(o[f]);
      const b = splitUrl(n[f]);
      if (a.prefix !== b.prefix) problems.push(`${id} ${f} 的域名或目录前缀变了：${a.prefix} → ${b.prefix}`);
    }
    // 其余内容字段：同版本必须逐字相同；版本已声明变更的只列出
    const skip = new Set([...GUARDED, ...URL_FIELDS, ...HASH_FIELDS, 'audience']);
    const otherDiff = [...new Set([...Object.keys(o), ...Object.keys(n)])]
      .filter((f) => !skip.has(f) && !same(o[f], n[f]));
    const guardedOther = otherDiff.filter((f) => f === 'homepage' || f === 'source');
    for (const f of guardedOther) problems.push(`${id} ${f} 变了：${JSON.stringify(o[f])} → ${JSON.stringify(n[f])}`);
    const restDiff = otherDiff.filter((f) => !guardedOther.includes(f));
    if (restDiff.length) {
      if (o.version === n.version) problems.push(`${id} 版本没变但内容字段变了：${restDiff.join('、')}`);
      else notes.push(`${id} 随版本变更同时改了内容字段：${restDiff.join('、')}`);
    }

    const hashChanged = [...HASH_FIELDS].filter((f) => !same(o[f], n[f]));
    const fileChanged = URL_FIELDS.some((f) => splitUrl(o[f]).file !== splitUrl(n[f]).file);
    if (problems.length) fails.push(...problems);
    else if ((hashChanged.length || fileChanged) && o.version === n.version) {
      hashOnly.push(`${id}（${o.version}）：${[...hashChanged, ...(fileChanged ? ['包文件名'] : [])].join('、')}`);
    }
    rows.push([id, o.version, n.version, problems.length ? '异常' : verState, problems.length ? problems.join('；') : (hashChanged.length ? `${hashChanged.join('、')}变` : '')]);
  }

  for (const [id, p] of Object.entries(decl.versions)) {
    if (!usedVersionDecl.has(id) && !fails.some((f) => f.startsWith(`${id} `))) {
      fails.push(`声明了 ${id} 版本 ${p[0]} → ${p[1]}，但清单里没有这个变化`);
    }
  }
  for (const id of decl.add) if (!usedAdd.has(id)) fails.push(`声明了允许新增 ${id}，但新清单里没有新增它`);
  for (const id of decl.remove) if (!usedRemove.has(id)) fails.push(`声明了允许消失 ${id}，但它没有消失`);

  // 主程序
  const oh = oldC.latestHost || {};
  const nh = newC.latestHost || {};
  const hostRow = [oh.version ?? '—', nh.version ?? '—'];
  if (decl.host) {
    if (oh.version !== decl.host[0] || nh.version !== decl.host[1]) {
      fails.push(`主程序版本与声明不符：声明 ${decl.host[0]} → ${decl.host[1]}，实际 ${oh.version} → ${nh.version}`);
    }
  } else if (oh.version !== nh.version) {
    fails.push(`主程序版本变了且未声明：${oh.version} → ${nh.version}`);
  }
  for (const f of new Set([...Object.keys(oh), ...Object.keys(nh)])) {
    if (f === 'version' || HOST_HASH_FIELDS.has(f)) continue;
    if (HOST_URL_FIELDS.includes(f)) {
      if (oh[f] === undefined || nh[f] === undefined) { fails.push(`主程序字段 ${f} 一边有一边没有`); continue; }
      const a = splitUrl(oh[f]);
      const b = splitUrl(nh[f]);
      if (a.prefix !== b.prefix) fails.push(`主程序 ${f} 的域名或目录前缀变了：${a.prefix} → ${b.prefix}`);
    } else if (!same(oh[f], nh[f])) {
      fails.push(`主程序字段 ${f} 变了：${JSON.stringify(oh[f])} → ${JSON.stringify(nh[f])}`);
    }
  }
  for (const f of HOST_HASH_FIELDS) {
    if (!same(oh[f], nh[f])) notes.push(`主程序 ${f} 变了（正常，随新包变化；请与本机文件指纹核对）`);
  }

  return { fails, hashOnly, notes, rows, hostRow, counts: [oldC.tools.length, newC.tools.length] };
}

const WIDE = /[\u1100-\u115f\u2e80-\ua4cf\uac00-\ud7a3\uf900-\ufaff\uff00-\uff60\uffe0-\uffe6]/;
const displayWidth = (s) => [...String(s)].reduce((a, ch) => a + (WIDE.test(ch) ? 2 : 1), 0);

function pad(s, w) {
  return String(s) + ' '.repeat(Math.max(0, w - displayWidth(s)));
}

function main() {
  const { files, decl } = parseArgs(process.argv.slice(2));
  const oldC = load(files[0]);
  const newC = load(files[1]);
  const r = compare(oldC, newC, decl);

  console.log(`条目数：旧 ${r.counts[0]}，新 ${r.counts[1]}；主程序：${r.hostRow[0]} → ${r.hostRow[1]}`);
  const header = ['id', '旧版本', '新版本', '状态', '说明'];
  const widths = header.map((h, i) => Math.max(...[header, ...r.rows].map((row) => displayWidth(row[i]))));
  const line = (row) => row.map((c, i) => pad(c, widths[i])).join(' | ').trimEnd();
  console.log(line(header));
  console.log(widths.map((w) => '-'.repeat(w)).join('-+-'));
  for (const row of r.rows) console.log(line(row));
  if (r.hashOnly.length) {
    console.log(`\n只有哈希/字节数/包文件名变的条目（${r.hashOnly.length} 个，不算失败，请知悉）：`);
    for (const h of r.hashOnly) console.log(`  - ${h}`);
  }
  for (const n of r.notes) console.log(`  提示：${n}`);
  if (r.fails.length) {
    console.log(`\n未通过：${r.fails.length} 项声明之外的变化`);
    for (const f of r.fails) console.log(`  x ${f}`);
    process.exit(1);
  }
  console.log('\n通过：没有声明之外的变化。');
}

main();
