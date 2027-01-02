import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const SCRIPT = path.join(SCRIPT_DIR, 'ensure-global-config.mjs');
const TEMPLATE = path.resolve(SCRIPT_DIR, '../templates/z-git.jsonc');
const TEMPLATE_TEXT = fs.readFileSync(TEMPLATE, 'utf8');

function makeEnv() {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'z-git-init-'));
  const home = path.join(base, 'home');
  fs.mkdirSync(home);
  return { base, home };
}

function withEnv(fn) {
  const env = makeEnv();
  try {
    fn(env);
  } finally {
    fs.rmSync(env.base, { recursive: true, force: true });
  }
}

function runInit(env) {
  return spawnSync(process.execPath, [SCRIPT], {
    cwd: env.base,
    encoding: 'utf8',
    env: { ...process.env, HOME: env.home }
  });
}

function globalPath(env) {
  return path.join(env.home, '.z', 'z-git.jsonc');
}

test('全局配置缺失时从内置模板创建并报告路径与来源', () => {
  withEnv((env) => {
    const r = runInit(env);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('全局配置已初始化: ' + globalPath(env)), r.stdout);
    assert.ok(r.stdout.includes('全局配置初始化来源: ' + TEMPLATE), r.stdout);
    assert.equal(fs.existsSync(globalPath(env)), true);
    assert.equal(fs.readFileSync(globalPath(env), 'utf8'), TEMPLATE_TEXT);
    assert.equal(fs.existsSync(path.join(env.base, '.z')), false);
  });
});

test('全局配置已存在时保持原样', () => {
  withEnv((env) => {
    const custom =
      '// CUSTOM GLOBAL\n\n' +
      TEMPLATE_TEXT.replace('"strategy": "gitflow"', '"strategy": "github-flow"');
    fs.mkdirSync(path.dirname(globalPath(env)), { recursive: true });
    fs.writeFileSync(globalPath(env), custom);
    const before = fs.readFileSync(globalPath(env), 'utf8');
    const r = runInit(env);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('全局配置已存在: ' + globalPath(env)), r.stdout);
    assert.equal(fs.readFileSync(globalPath(env), 'utf8'), before);
  });
});

test('全局配置创建失败时报错退出且不留下文件', () => {
  withEnv((env) => {
    fs.writeFileSync(path.join(env.home, '.z'), 'blocked by regular file');
    const r = runInit(env);
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /^z-git 初始化错误: /);
    assert.match(r.stderr, /写入配置失败/);
    assert.equal(fs.existsSync(globalPath(env)), false);
    assert.equal(fs.readFileSync(path.join(env.home, '.z'), 'utf8'), 'blocked by regular file');
  });
});

test('全局配置已存在但无法解析或校验失败时报错且不改写', () => {
  withEnv((env) => {
    fs.mkdirSync(path.dirname(globalPath(env)), { recursive: true });
    const broken = '// broken {\n';
    fs.writeFileSync(globalPath(env), broken);
    let r = runInit(env);
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /^z-git 初始化错误: /);
    assert.match(r.stderr, /JSONC 解析失败/);
    assert.equal(fs.readFileSync(globalPath(env), 'utf8'), broken);

    const invalid = TEMPLATE_TEXT.replace('"strategy": "gitflow"', '"strategy": "unknown"');
    fs.writeFileSync(globalPath(env), invalid);
    r = runInit(env);
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /^z-git 初始化错误: /);
    assert.match(r.stderr, /全局配置校验失败/);
    assert.match(r.stderr, /strategy/);
    assert.equal(fs.readFileSync(globalPath(env), 'utf8'), invalid);
  });
});
