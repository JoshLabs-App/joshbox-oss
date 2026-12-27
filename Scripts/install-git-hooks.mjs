#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const rootDir = resolve(dirname(fileURLToPath(import.meta.url)), '..');
if (!existsSync(resolve(rootDir, '.git'))) {
  process.exit(0);
}

const repoHookPath = resolve(rootDir, '.githooks/pre-commit');
mkdirSync(dirname(repoHookPath), { recursive: true });
writeFileSync(repoHookPath, '#!/bin/sh\nexec node Scripts/pre-commit-fast.mjs\n', 'utf8');
chmodSync(repoHookPath, 0o755);

execFileSync('git', ['config', 'core.hooksPath', '.githooks'], { cwd: rootDir });

const gitHookRel = execFileSync('git', ['rev-parse', '--git-dir'], {
  cwd: rootDir,
  encoding: 'utf8',
}).trim();
const fallbackHook = resolve(rootDir, gitHookRel, 'hooks/pre-commit');
mkdirSync(dirname(fallbackHook), { recursive: true });
writeFileSync(fallbackHook, '#!/bin/sh\nexec node Scripts/pre-commit-fast.mjs\n', 'utf8');
chmodSync(fallbackHook, 0o755);

console.log(`✅ Git pre-commit hook 已激活 (.githooks/pre-commit)`);
