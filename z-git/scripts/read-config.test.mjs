import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const SCRIPT = path.join(SCRIPT_DIR, 'read-config.mjs');
const TEMPLATE = path.resolve(SCRIPT_DIR, '../templates/z-git.jsonc');

test('读取合法 JSONC 配置时输出格式化 JSON', () => {
  const r = spawnSync(process.execPath, [SCRIPT, TEMPLATE], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const parsed = JSON.parse(r.stdout);
  assert.equal(parsed.strategy, 'gitflow');
});

test('读取损坏或不合法配置时报错并以非零退出', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'z-git-read-'));
  try {
    const broken = path.join(dir, 'broken.jsonc');
    fs.writeFileSync(broken, '// broken {\n');
    let r = spawnSync(process.execPath, [SCRIPT, broken], { encoding: 'utf8' });
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /^z-git 配置读取错误: /);
    assert.match(r.stderr, /JSONC 解析失败/);

    const invalid = path.join(dir, 'invalid.jsonc');
    fs.writeFileSync(invalid, fs.readFileSync(TEMPLATE, 'utf8').replace('"strategy": "gitflow"', '"strategy": "unknown"'));
    r = spawnSync(process.execPath, [SCRIPT, invalid], { encoding: 'utf8' });
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /^z-git 配置读取错误: /);
    assert.match(r.stderr, /配置校验失败/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

