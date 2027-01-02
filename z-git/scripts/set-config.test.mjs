import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const SCRIPT = path.join(SCRIPT_DIR, 'set-config.mjs');
const TEMPLATE = path.resolve(SCRIPT_DIR, '../templates/z-git.jsonc');
const TEMPLATE_TEXT = fs.readFileSync(TEMPLATE, 'utf8');

function makeEnv() {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'z-git-set-'));
  const home = path.join(base, 'home');
  const repo = path.join(base, 'repo');
  fs.mkdirSync(home);
  fs.mkdirSync(repo);
  const init = spawnSync('git', ['init', '-q'], { cwd: repo, encoding: 'utf8' });
  assert.equal(init.status, 0, init.stderr);
  return { base, home, repo };
}

function withEnv(fn) {
  const env = makeEnv();
  try {
    fn(env);
  } finally {
    fs.rmSync(env.base, { recursive: true, force: true });
  }
}

function runSet(env, args, options = {}) {
  return spawnSync(process.execPath, [SCRIPT, ...args], {
    cwd: options.cwd || env.repo,
    encoding: 'utf8',
    env: { ...process.env, HOME: env.home }
  });
}

function workspacePath(env) {
  return path.join(env.repo, '.z', 'z-git.jsonc');
}

function globalPath(env) {
  return path.join(env.home, '.z', 'z-git.jsonc');
}

function readWorkspace(env) {
  return fs.readFileSync(workspacePath(env), 'utf8');
}

function writeInitialWorkspace(env, content = TEMPLATE_TEXT) {
  fs.mkdirSync(path.join(env.repo, '.z'), { recursive: true });
  fs.writeFileSync(workspacePath(env), content);
}

function commentLines(text) {
  return text.split('\n').filter((line) => line.trim().startsWith('//'));
}

test('工作区缺失时先初始化全局配置，再复制到工作区并支持两个示例赋值且保留注释', () => {
  withEnv((env) => {
    const first = runSet(env, [
      'branches.production[0].name=master',
      'prBase.release/*=master',
      'prBase.hotfix/*=master'
    ]);
    assert.equal(first.status, 0, first.stderr);
    assert.ok(first.stdout.includes('全局配置已初始化: ' + globalPath(env)), first.stdout);
    assert.ok(first.stdout.includes('全局配置初始化来源: ' + TEMPLATE), first.stdout);
    assert.ok(first.stdout.includes('配置已更新: ' + workspacePath(env)));
    assert.ok(first.stdout.includes('初始化来源: ' + globalPath(env)), first.stdout);
    assert.ok(first.stdout.includes('修改路径: branches.production[0].name'));
    assert.ok(first.stdout.includes('原值: "main"'));
    assert.ok(first.stdout.includes('新值: "master"'));
    assert.equal(fs.existsSync(globalPath(env)), true);
    assert.equal(fs.readFileSync(globalPath(env), 'utf8'), TEMPLATE_TEXT);

    const afterFirstExpected = TEMPLATE_TEXT
      .replace('"name": "main"', '"name": "master"')
      .replace('"release/*": "main"', '"release/*": "master"')
      .replace('"hotfix/*": "main"', '"hotfix/*": "master"');
    assert.equal(readWorkspace(env), afterFirstExpected);
    assert.deepEqual(commentLines(readWorkspace(env)), commentLines(TEMPLATE_TEXT));

    const second = runSet(env, ['branches.production[0].prOnly=false']);
    assert.equal(second.status, 0, second.stderr);
    assert.ok(!second.stdout.includes('初始化来源'));
    assert.ok(second.stdout.includes('原值: true'));
    assert.ok(second.stdout.includes('新值: false'));
    const afterSecondExpected = afterFirstExpected.replace('"prOnly": true', '"prOnly": false');
    assert.notEqual(afterSecondExpected, afterFirstExpected);
    assert.equal(readWorkspace(env), afterSecondExpected);
    assert.deepEqual(commentLines(readWorkspace(env)), commentLines(TEMPLATE_TEXT));
    assert.equal(fs.readFileSync(globalPath(env), 'utf8'), TEMPLATE_TEXT);
  });
});

test('嵌套对象与布尔、数字、JSON 字符串、原始正则和含斜杠的键生效且保留其余文本', () => {
  withEnv((env) => {
    let r = runSet(env, ['commit.headerMaxLength=100']);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('原值: 72'));
    assert.ok(r.stdout.includes('新值: 100'));
    assert.equal(
      readWorkspace(env),
      TEMPLATE_TEXT.replace('"headerMaxLength": 72', '"headerMaxLength": 100')
    );

    const beforePolicy = readWorkspace(env);
    r = runSet(env, ['policy.allowNoVerify=true']);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('原值: false'));
    assert.ok(r.stdout.includes('新值: true'));
    const expectedPolicy = beforePolicy.replace('"allowNoVerify": false', '"allowNoVerify": true');
    assert.notEqual(expectedPolicy, beforePolicy);
    assert.equal(readWorkspace(env), expectedPolicy);

    const beforePattern = readWorkspace(env);
    r = runSet(env, ['branches.featurePattern=(feature|fix)/[\\w-]+']);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('新值: "(feature|fix)/[\\\\w-]+"'));
    const expectedPattern = beforePattern.replace(
      '"(feature|fix|docs|refactor|chore)/[\\\\w-]+"',
      '"(feature|fix)/[\\\\w-]+"'
    );
    assert.notEqual(expectedPattern, beforePattern);
    assert.equal(readWorkspace(env), expectedPattern);
    const patternLine = readWorkspace(env)
      .split('\n')
      .find((line) => line.includes('"featurePattern"'));
    assert.ok(patternLine.includes('"(feature|fix)/[\\\\w-]+"'), patternLine);

    const beforePrBase = readWorkspace(env);
    r = runSet(env, ['prBase.feature/*=main']);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('原值: "develop"'));
    assert.ok(r.stdout.includes('新值: "main"'));
    const expectedPrBase = beforePrBase.replace('"feature/*": "develop"', '"feature/*": "main"');
    assert.notEqual(expectedPrBase, beforePrBase);
    assert.equal(readWorkspace(env), expectedPrBase);
    const prBaseLine = readWorkspace(env)
      .split('\n')
      .find((line) => line.includes('"feature/*"'));
    assert.ok(prBaseLine.includes('// 功能分支 → develop'), prBaseLine);

    const beforeStrategy = readWorkspace(env);
    r = runSet(env, ['strategy="trunk-based"']);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('原值: "gitflow"'));
    assert.ok(r.stdout.includes('新值: "trunk-based"'));
    const expectedStrategy = beforeStrategy.replace('"strategy": "gitflow"', '"strategy": "trunk-based"');
    assert.notEqual(expectedStrategy, beforeStrategy);
    assert.equal(readWorkspace(env), expectedStrategy);
  });
});

test('--global 只写全局文件：缺失时按内置模板创建，不改已有工作区配置', () => {
  withEnv((env) => {
    const customWorkspace =
      '// WORKSPACE CUSTOM\n' +
      TEMPLATE_TEXT.replace('"strategy": "gitflow"', '"strategy": "github-flow"');
    writeInitialWorkspace(env, customWorkspace);

    let r = runSet(env, [
      '--global',
      'branches.production[0].name=master',
      'prBase.release/*=master',
      'prBase.hotfix/*=master'
    ], { cwd: env.base });
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('配置已更新: ' + globalPath(env)));
    assert.ok(r.stdout.includes('初始化来源: ' + TEMPLATE));
    assert.ok(r.stdout.includes('全局配置已初始化: ' + globalPath(env)), r.stdout);
    assert.ok(r.stdout.includes('全局配置初始化来源: ' + TEMPLATE), r.stdout);
    assert.equal(readWorkspace(env), customWorkspace);
    const expectedGlobal = TEMPLATE_TEXT
      .replace('"name": "main"', '"name": "master"')
      .replace('"release/*": "main"', '"release/*": "master"')
      .replace('"hotfix/*": "main"', '"hotfix/*": "master"');
    const globalAfterFirst = fs.readFileSync(globalPath(env), 'utf8');
    assert.equal(globalAfterFirst, expectedGlobal);
    assert.deepEqual(commentLines(globalAfterFirst), commentLines(TEMPLATE_TEXT));

    r = runSet(env, ['--global', 'branches.production[0].prOnly=false'], { cwd: env.repo });
    assert.equal(r.status, 0, r.stderr);
    assert.ok(!r.stdout.includes('初始化来源'));
    const globalAfterSecond = fs.readFileSync(globalPath(env), 'utf8');
    assert.equal(globalAfterSecond, globalAfterFirst.replace('"prOnly": true', '"prOnly": false'));
    assert.equal(readWorkspace(env), customWorkspace);
  });
});

test('工作区缺失且存在全局默认时，从全局初始化并保留注释与空行', () => {
  withEnv((env) => {
    const globalBefore =
      '// GLOBAL MARKER\n\n' +
      TEMPLATE_TEXT.replace('"strategy": "gitflow"', '"strategy": "github-flow"');
    fs.mkdirSync(path.dirname(globalPath(env)), { recursive: true });
    fs.writeFileSync(globalPath(env), globalBefore);

    const r = runSet(env, ['commit.headerMaxLength=80']);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(r.stdout.includes('初始化来源: ' + globalPath(env)));
    assert.ok(!r.stdout.includes('初始化来源: ' + TEMPLATE));
    const expected = globalBefore.replace('"headerMaxLength": 72', '"headerMaxLength": 80');
    const workspaceAfter = readWorkspace(env);
    assert.equal(workspaceAfter, expected);
    assert.ok(workspaceAfter.startsWith('// GLOBAL MARKER\n\n'));
    assert.deepEqual(commentLines(workspaceAfter), commentLines(globalBefore));
    assert.equal(fs.readFileSync(globalPath(env), 'utf8'), globalBefore);
  });
});

test('非法参数、非法路径与越界下标报错且不改文件', () => {
  withEnv((env) => {
    writeInitialWorkspace(env);
    const before = readWorkspace(env);
    const cases = [
      { args: [], pattern: /用法/ },
      { args: ['--unknown', 'strategy=gitflow'], pattern: /未知选项/ },
      { args: ['--global', '--global', 'strategy=gitflow'], pattern: /--global 只能出现一次/ },
      { args: ['strategy'], pattern: /必须形如/ },
      { args: ['=gitflow'], pattern: /必须形如/ },
      { args: ['branches..production=x'], pattern: /配置路径不合法/ },
      { args: ['branches.production[name].name=x'], pattern: /数组下标必须是非负整数/ },
      { args: ['branches.production[0].missing=x'], pattern: /路径不存在/ },
      { args: ['branches.production[9].name=x'], pattern: /数组下标越界/ },
      { args: ['policy.allowForcePush.x=1'], pattern: /路径不存在/ }
    ];
    for (const c of cases) {
      const r = runSet(env, c.args);
      const label = JSON.stringify(c.args);
      assert.notEqual(r.status, 0, label);
      assert.equal(r.stdout, '', label);
      assert.match(r.stderr, /^z-git set 错误: /, label + ' stderr=' + r.stderr);
      assert.match(r.stderr, c.pattern, label + ' stderr=' + r.stderr);
      assert.equal(readWorkspace(env), before, label);
    }
  });
});

test('类型、枚举或正则不合法时拒绝写回且保持原文件不变', () => {
  withEnv((env) => {
    writeInitialWorkspace(env);
    const before = readWorkspace(env);
    const cases = [
      {
        args: ['branches.production[0].prOnly=yes'],
        pattern: /branches\.production\[0\]\.prOnly 必须是 boolean/
      },
      { args: ['policy.allowNoVerify=1'], pattern: /policy\.allowNoVerify 必须是 boolean/ },
      {
        args: ['branches.production[0].name=true'],
        pattern: /branches\.production\[0\]\.name 必须是 非空字符串/
      },
      { args: ['branches.featurePattern=(['], pattern: /不是合法正则/ },
      { args: ['mergeStrategy.release=fast'], pattern: /mergeStrategy\.release 必须是/ },
      { args: ['onMissingConfig=maybe'], pattern: /onMissingConfig 必须是/ },
      {
        args: ['commit.headerMaxLength=70.5'],
        pattern: /commit\.headerMaxLength 必须是 正整数/
      },
      { args: ['prBase.feature/*=[bad'], pattern: /值不是合法 JSON/ },
      { args: ['strategy="unterminated'], pattern: /值不是合法 JSON/ }
    ];
    for (const c of cases) {
      const r = runSet(env, c.args);
      const label = JSON.stringify(c.args);
      assert.notEqual(r.status, 0, label);
      assert.equal(r.stdout, '', label);
      assert.match(r.stderr, /^z-git set 错误: /, label + ' stderr=' + r.stderr);
      assert.match(r.stderr, c.pattern, label + ' stderr=' + r.stderr);
      assert.equal(readWorkspace(env), before, label);
    }
  });
});

test('配置缺失时参数或校验失败不会创建 .z 目录或配置文件', () => {
  withEnv((env) => {
    let r = runSet(env, ['branches.production[9].name=master']);
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /数组下标越界/);
    assert.equal(fs.existsSync(path.join(env.repo, '.z')), false);
    assert.equal(fs.existsSync(path.join(env.home, '.z')), false);

    r = runSet(env, ['policy.allowForcePush=1']);
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /配置校验失败/);
    assert.equal(fs.existsSync(path.join(env.repo, '.z')), false);
    assert.equal(fs.existsSync(path.join(env.home, '.z')), false);

    r = runSet(env, ['--global', 'prBase.feature/*=[bad'], { cwd: env.base });
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /值不是合法 JSON/);
    assert.equal(fs.existsSync(path.join(env.home, '.z')), false);

    r = runSet(env, ['--global', 'policy.allowForcePush=1'], { cwd: env.base });
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /配置校验失败/);
    assert.equal(fs.existsSync(path.join(env.home, '.z')), false);
  });
});

test('工作区模式在非 Git 仓库目录报错且不创建文件', () => {
  withEnv((env) => {
    const r = runSet(env, ['strategy=github-flow'], { cwd: env.home });
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /不在 Git 仓库中/);
    assert.equal(fs.existsSync(path.join(env.home, '.z')), false);
  });
});

test('从仓库子目录运行工作区模式会写入仓库根 .z/z-git.jsonc', () => {
  withEnv((env) => {
    const subdir = path.join(env.repo, 'src', 'nested');
    fs.mkdirSync(subdir, { recursive: true });
    const r = runSet(env, ['strategy=github-flow'], { cwd: subdir });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(fs.existsSync(workspacePath(env)), true);
    assert.equal(fs.existsSync(path.join(subdir, '.z')), false);
    assert.equal(
      readWorkspace(env),
      TEMPLATE_TEXT.replace('"strategy": "gitflow"', '"strategy": "github-flow"')
    );
  });
});

test('支持含块注释与尾逗号的 JSONC 配置并保持原样', () => {
  withEnv((env) => {
    const custom = TEMPLATE_TEXT
      .replace('    "strategy": "gitflow",', '    /* 块注释 */\n    "strategy": "gitflow",')
      .replace('    "onMissingConfig": "ask"\n}', '    "onMissingConfig": "ask",\n}');
    assert.notEqual(custom, TEMPLATE_TEXT);
    assert.ok(custom.includes('/* 块注释 */'));
    assert.ok(custom.includes('"onMissingConfig": "ask",'));
    writeInitialWorkspace(env, custom);

    const r = runSet(env, ['strategy=github-flow']);
    assert.equal(r.status, 0, r.stderr);
    const expected = custom.replace('"strategy": "gitflow"', '"strategy": "github-flow"');
    assert.equal(readWorkspace(env), expected);
    assert.ok(readWorkspace(env).includes('/* 块注释 */'));
    assert.ok(readWorkspace(env).includes('"onMissingConfig": "ask",'));
  });
});

test('全局配置创建失败时工作区修改不落盘且不继续', () => {
  withEnv((env) => {
    writeInitialWorkspace(env);
    const before = readWorkspace(env);
    fs.writeFileSync(path.join(env.home, '.z'), 'blocked by regular file');

    const r = runSet(env, ['strategy=github-flow']);
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /^z-git set 错误: /);
    assert.match(r.stderr, /写入配置失败/);
    assert.equal(readWorkspace(env), before);
    assert.equal(fs.readFileSync(path.join(env.home, '.z'), 'utf8'), 'blocked by regular file');
  });
});

test('已存在的全局配置损坏时校验失败且工作区配置不被改写', () => {
  withEnv((env) => {
    writeInitialWorkspace(env);
    const before = readWorkspace(env);
    const broken = '// broken {\n';
    fs.mkdirSync(path.dirname(globalPath(env)), { recursive: true });
    fs.writeFileSync(globalPath(env), broken);

    const r = runSet(env, ['strategy=github-flow']);
    assert.notEqual(r.status, 0);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /^z-git set 错误: /);
    assert.match(r.stderr, /JSONC 解析失败/);
    assert.equal(readWorkspace(env), before);
    assert.equal(fs.readFileSync(globalPath(env), 'utf8'), broken);
  });
});

test('枚举、跨字段引用、未知字段与 strict/infer 冲突被拒绝且不改文件', () => {
  withEnv((env) => {
    writeInitialWorkspace(env);
    const before = readWorkspace(env);
    const cases = [
      { args: ['strategy=unknown'], pattern: /strategy 必须是/ },
      { args: ['commit.convention=gitmoji'], pattern: /commit\.convention 必须是 "conventional"/ },
      { args: ['onMissingConfig=infer'], pattern: /strict 为 true 时 onMissingConfig 不能是 "infer"/ },
      { args: ['backMerge.release[0]=nonexistent'], pattern: /backMerge\.release\[0\] 指向未声明的分支/ },
      { args: ['prBase.feature/*=nonexistent'], pattern: /prBase\.feature\/\* 指向未声明的分支/ }
    ];
    for (const c of cases) {
      const r = runSet(env, c.args);
      const label = JSON.stringify(c.args);
      assert.notEqual(r.status, 0, label);
      assert.equal(r.stdout, '', label);
      assert.match(r.stderr, /^z-git set 错误: /, label + ' stderr=' + r.stderr);
      assert.match(r.stderr, c.pattern, label + ' stderr=' + r.stderr);
      assert.equal(readWorkspace(env), before, label);
    }

    const withUnknown = TEMPLATE_TEXT.replace(
      '    "strategy": "gitflow",',
      '    "strategy": "gitflow",\n    "extraField": true,'
    );
    assert.notEqual(withUnknown, TEMPLATE_TEXT);
    writeInitialWorkspace(env, withUnknown);
    const r = runSet(env, ['strategy=github-flow']);
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /^z-git set 错误: /);
    assert.match(r.stderr, /extraField 是未知字段/);
    assert.equal(readWorkspace(env), withUnknown);
  });
});

test('一次传多个赋值时整批校验并原子写入，任意一条失败则整批不写', () => {
  withEnv((env) => {
    writeInitialWorkspace(env);
    const before = readWorkspace(env);
    let r = runSet(env, [
      'branches.production[0].name=master',
      'prBase.release/*=master',
      'prBase.hotfix/*=master'
    ]);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(
      readWorkspace(env),
      before
        .replace('"name": "main"', '"name": "master"')
        .replace('"release/*": "main"', '"release/*": "master"')
        .replace('"hotfix/*": "main"', '"hotfix/*": "master"')
    );

    const beforeInvalid = readWorkspace(env);
    r = runSet(env, ['strategy=github-flow', 'policy.allowForcePush=1']);
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /^z-git set 错误: /);
    assert.equal(readWorkspace(env), beforeInvalid);
  });
});
