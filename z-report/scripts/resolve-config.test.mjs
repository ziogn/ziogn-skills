import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync, realpathSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const script = path.join(here, 'resolve-config.mjs');
const fixtures = path.join(here, 'fixtures');

function run(args) {
  return spawnSync(process.execPath, [script, ...args], { encoding: 'utf8' });
}

test('resolve 合并 include 且声明方优先', () => {
  const r = run(['resolve', path.join(fixtures, 'merge', 'root.json')]);
  assert.equal(r.status, 0, r.stderr);
  const out = JSON.parse(r.stdout);
  const byKey = Object.fromEntries(out.config.map((c) => [c.key, c.supportFileType]));
  assert.deepEqual(byKey['共享'], ['markdown']);
  assert.deepEqual(byKey['子级'], ['html', 'markdown']);
  assert.deepEqual(out.storageLocation, { '/tmp/z-report-merge-fixture': './reports' });
  assert.equal(Object.hasOwn(out, 'apiPath'), false);
  assert.equal(Object.hasOwn(out, 'storagePath'), false);
});

test('resolve 检测循环 include', () => {
  const r = run(['resolve', path.join(fixtures, 'cycle', 'a.json')]);
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /循环引用/);
});

test('match-storage 命中时取最长真实路径前缀并拼目标目录', () => {
  const tmp = mkdtempSync(path.join(tmpdir(), 'z-report-match-'));
  try {
    const ws = path.join(tmp, 'a', 'b');
    mkdirSync(ws, { recursive: true });
    const cfg = path.join(tmp, 'config.json');
    writeFileSync(cfg, JSON.stringify({ storageLocation: { [tmp]: './top', [ws]: './docs/reports' } }));
    const r = run(['match-storage', ws, '--config', cfg, '--skill-dir', path.join(tmp, 'skill')]);
    assert.equal(r.status, 0, r.stderr);
    const out = JSON.parse(r.stdout);
    assert.equal(out.fallback, false);
    assert.equal(out.matchedKey, realpathSync(ws));
    assert.equal(out.targetDir, path.join(realpathSync(ws), 'docs', 'reports'));
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test('match-storage 不把 /a/b 命中 /a/bc，未命中回退技能目录 reports', () => {
  const tmp = mkdtempSync(path.join(tmpdir(), 'z-report-prefix-'));
  try {
    const b = path.join(tmp, 'a', 'b');
    const bc = path.join(tmp, 'a', 'bc');
    const skillDir = path.join(tmp, 'skill');
    mkdirSync(b, { recursive: true });
    mkdirSync(bc, { recursive: true });
    mkdirSync(skillDir, { recursive: true });
    const cfg = path.join(tmp, 'config.json');
    writeFileSync(cfg, JSON.stringify({ storageLocation: { [b]: './docs' } }));
    const r = run(['match-storage', bc, '--config', cfg, '--skill-dir', skillDir]);
    assert.equal(r.status, 0, r.stderr);
    const out = JSON.parse(r.stdout);
    assert.equal(out.fallback, true);
    assert.equal(out.matchedKey, null);
    assert.equal(out.targetDir, path.join(realpathSync(skillDir), 'reports'));
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test('check 校验仓库配置与模板一致', () => {
  const r = run(['check']);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /check 通过/);
});
