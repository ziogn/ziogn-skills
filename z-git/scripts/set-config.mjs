#!/usr/bin/env node
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const SCRIPT_PATH = fileURLToPath(import.meta.url);
const SCRIPT_DIR = path.dirname(SCRIPT_PATH);
const TEMPLATE_PATH = path.resolve(SCRIPT_DIR, '../templates/z-git.jsonc');
const USAGE = '用法: /z-git set [--global] <path>=<value> [<path>=<value> ...]';
const MERGE_STRATEGIES = ['no-ff', 'ff', 'squash', 'rebase'];
const ON_MISSING_VALUES = ['ask', 'refuse', 'infer'];
const STRATEGIES = ['gitflow', 'github-flow', 'trunk-based'];

class SetConfigError extends Error {}

class JsoncParser {
  constructor(src) {
    this.src = src;
    this.i = 0;
  }

  fail(message) {
    throw new SetConfigError('JSONC 解析失败（偏移 ' + this.i + '）：' + message);
  }

  skipTrivia() {
    const src = this.src;
    const len = src.length;
    while (this.i < len) {
      const c = src[this.i];
      if (c === ' ' || c === '\t' || c === '\n' || c === '\r') {
        this.i++;
        continue;
      }
      if (c === '/' && src[this.i + 1] === '/') {
        this.i += 2;
        while (this.i < len && src[this.i] !== '\n') this.i++;
        continue;
      }
      if (c === '/' && src[this.i + 1] === '*') {
        const start = this.i;
        this.i += 2;
        while (this.i < len && !(src[this.i] === '*' && src[this.i + 1] === '/')) this.i++;
        if (this.i >= len) {
          this.i = start;
          this.fail('块注释未闭合');
        }
        this.i += 2;
        continue;
      }
      break;
    }
  }

  parse() {
    if (this.src.charCodeAt(0) === 0xFEFF) this.i = 1;
    this.skipTrivia();
    if (this.i >= this.src.length) this.fail('文件为空');
    const root = this.parseValue();
    this.skipTrivia();
    if (this.i < this.src.length) this.fail('根值后有多余内容');
    return root;
  }

  parseValue() {
    this.skipTrivia();
    if (this.i >= this.src.length) this.fail('缺少值');
    const c = this.src[this.i];
    if (c === '{') return this.parseObject();
    if (c === '[') return this.parseArray();
    if (c === '"') return this.parseString();
    if (c === '-' || (c >= '0' && c <= '9')) return this.parseNumber();
    const literals = [
      ['true', true, 'boolean'],
      ['false', false, 'boolean'],
      ['null', null, 'null']
    ];
    for (const [word, value, type] of literals) {
      if (this.src.startsWith(word, this.i)) {
        const start = this.i;
        this.i += word.length;
        return { type, value, start, end: this.i };
      }
    }
    this.fail('无法识别的值');
  }

  parseObject() {
    const node = { type: 'object', start: this.i, end: -1, props: [], value: Object.create(null) };
    this.i++;
    this.skipTrivia();
    if (this.src[this.i] === '}') {
      this.i++;
      node.end = this.i;
      return node;
    }
    while (true) {
      this.skipTrivia();
      if (this.src[this.i] !== '"') this.fail('对象键必须是双引号字符串');
      const keyNode = this.parseString();
      this.skipTrivia();
      if (this.src[this.i] !== ':') this.fail('对象键后缺少冒号');
      this.i++;
      const valueNode = this.parseValue();
      if (Object.prototype.hasOwnProperty.call(node.value, keyNode.value)) {
        this.fail('对象存在重复键 "' + keyNode.value + '"');
      }
      node.props.push({ key: keyNode.value, value: valueNode });
      node.value[keyNode.value] = valueNode.value;
      this.skipTrivia();
      const c = this.src[this.i];
      if (c === ',') {
        this.i++;
        this.skipTrivia();
        if (this.src[this.i] === '}') {
          this.i++;
          node.end = this.i;
          return node;
        }
        continue;
      }
      if (c === '}') {
        this.i++;
        node.end = this.i;
        return node;
      }
      this.fail('对象成员之间缺少逗号或右花括号');
    }
  }

  parseArray() {
    const node = { type: 'array', start: this.i, end: -1, items: [], value: [] };
    this.i++;
    this.skipTrivia();
    if (this.src[this.i] === ']') {
      this.i++;
      node.end = this.i;
      return node;
    }
    while (true) {
      const valueNode = this.parseValue();
      node.items.push(valueNode);
      node.value.push(valueNode.value);
      this.skipTrivia();
      const c = this.src[this.i];
      if (c === ',') {
        this.i++;
        this.skipTrivia();
        if (this.src[this.i] === ']') {
          this.i++;
          node.end = this.i;
          return node;
        }
        continue;
      }
      if (c === ']') {
        this.i++;
        node.end = this.i;
        return node;
      }
      this.fail('数组元素之间缺少逗号或右方括号');
    }
  }

  parseString() {
    const start = this.i;
    if (this.src[this.i] !== '"') this.fail('期望字符串');
    this.i++;
    const len = this.src.length;
    while (this.i < len) {
      const c = this.src[this.i];
      if (c === '\\') {
        this.i += 2;
        continue;
      }
      if (c === '"') {
        this.i++;
        const raw = this.src.slice(start, this.i);
        let value;
        try {
          value = JSON.parse(raw);
        } catch (error) {
          this.i = start;
          this.fail('字符串不合法：' + error.message);
        }
        return { type: 'string', value, start, end: this.i };
      }
      if (c === '\n' || c === '\r' || c.charCodeAt(0) < 0x20) {
        this.fail('字符串中存在未转义的控制字符或换行');
      }
      this.i++;
    }
    this.i = start;
    this.fail('字符串未闭合');
  }

  parseNumber() {
    const match = /^-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/.exec(this.src.slice(this.i));
    if (!match) this.fail('数字格式不合法');
    const raw = match[0];
    const after = this.src[this.i + raw.length];
    if (after && /[0-9A-Za-z_$.]/.test(after)) this.fail('数字格式不合法');
    const value = Number(raw);
    if (!Number.isFinite(value)) this.fail('数字超出范围');
    const start = this.i;
    this.i += raw.length;
    return { type: 'number', value, start, end: this.i };
  }
}

function parsePath(pathText) {
  if (pathText.length === 0) throw new SetConfigError('配置路径不能为空');
  const segments = [];
  let i = 0;
  while (i < pathText.length) {
    const start = i;
    while (i < pathText.length && pathText[i] !== '.' && pathText[i] !== '[' && pathText[i] !== ']') i++;
    const key = pathText.slice(start, i);
    if (!key) throw new SetConfigError('配置路径不合法：' + pathText);
    const indices = [];
    while (i < pathText.length && pathText[i] === '[') {
      const close = pathText.indexOf(']', i + 1);
      if (close === -1) {
        throw new SetConfigError('配置路径不合法：' + pathText + '（数组下标缺少 ]）');
      }
      const indexText = pathText.slice(i + 1, close);
      if (!/^\d+$/.test(indexText)) {
        throw new SetConfigError('配置路径不合法：' + pathText + '（数组下标必须是非负整数）');
      }
      indices.push(Number(indexText));
      i = close + 1;
    }
    segments.push({ key, indices });
    if (i < pathText.length) {
      if (pathText[i] !== '.') throw new SetConfigError('配置路径不合法：' + pathText);
      i++;
      if (i === pathText.length) {
        throw new SetConfigError('配置路径不合法：' + pathText + '（末尾多出 .）');
      }
    }
  }
  return segments;
}

function parseAssignmentValue(raw) {
  if (raw === 'true') return true;
  if (raw === 'false') return false;
  if (raw === 'null') return null;
  if (/^-?(?:0|[1-9]\d*)(?:\.\d+)?$/.test(raw)) {
    const value = Number(raw);
    if (!Number.isFinite(value)) throw new SetConfigError('数字超出范围：' + raw);
    return value;
  }
  if (raw.startsWith('"') || raw.startsWith('{') || raw.startsWith('[')) {
    try {
      return JSON.parse(raw);
    } catch (error) {
      throw new SetConfigError('值不是合法 JSON：' + error.message);
    }
  }
  return raw;
}

function parseArgs(argv) {
  let isGlobal = false;
  const positional = [];
  for (const arg of argv) {
    if (arg === '--global') {
      if (isGlobal) throw new SetConfigError(USAGE + '\n--global 只能出现一次');
      isGlobal = true;
    } else if (arg.startsWith('--')) {
      throw new SetConfigError(USAGE + '\n未知选项：' + arg);
    } else {
      positional.push(arg);
    }
  }
  if (positional.length === 0) {
    throw new SetConfigError(USAGE + '\n至少提供一个 <path>=<value> 赋值参数');
  }
  const assignments = [];
  for (const assignment of positional) {
    const eq = assignment.indexOf('=');
    if (eq <= 0) {
      throw new SetConfigError(USAGE + '\n赋值参数必须形如 <path>=<value>，且路径不能为空');
    }
    assignments.push({
      rawPath: assignment.slice(0, eq),
      rawValue: assignment.slice(eq + 1)
    });
  }
  return { isGlobal, assignments };
}

function resolveTarget(root, segments, rawPath) {
  let node = root;
  for (const segment of segments) {
    if (node.type !== 'object') {
      throw new SetConfigError('路径不存在：' + rawPath + '（键 "' + segment.key + '" 的父级不是对象）');
    }
    const prop = node.props.find((item) => item.key === segment.key);
    if (!prop) {
      throw new SetConfigError('路径不存在：' + rawPath + '（找不到键 "' + segment.key + '"）');
    }
    node = prop.value;
    for (const index of segment.indices) {
      if (node.type !== 'array') {
        throw new SetConfigError('路径不存在：' + rawPath + '（键 "' + segment.key + '" 的值不是数组）');
      }
      if (index < 0 || index >= node.items.length) {
        throw new SetConfigError('数组下标越界：' + rawPath + '（下标 ' + index + '，长度 ' + node.items.length + '）');
      }
      node = node.items[index];
    }
  }
  return node;
}

function validateConfig(config) {
  const errors = [];
  const isObj = (value) => typeof value === 'object' && value !== null && !Array.isArray(value);
  const isString = (value) => typeof value === 'string';
  const isBool = (value) => typeof value === 'boolean';
  const isNum = (value) => typeof value === 'number' && Number.isFinite(value);
  const isPosInt = (value) => isNum(value) && Number.isInteger(value) && value > 0;
  const has = (obj, key) => Object.prototype.hasOwnProperty.call(obj, key);
  const joinPath = (base, key) => (base ? base + '.' + key : key);
  const rejectUnknownKeys = (obj, base, allowed) => {
    for (const key of Object.keys(obj)) {
      if (!allowed.includes(key)) errors.push(joinPath(base, key) + ' 是未知字段');
    }
  };

  const requireField = (obj, base, key) => {
    const full = joinPath(base, key);
    if (!has(obj, key)) {
      errors.push(full + ' 缺失');
      return { missing: true, value: undefined, path: full };
    }
    return { missing: false, value: obj[key], path: full };
  };

  const checkField = (obj, base, key, typeName, predicate) => {
    const field = requireField(obj, base, key);
    if (field.missing) return undefined;
    if (!predicate(field.value)) {
      errors.push(field.path + ' 必须是 ' + typeName);
      return undefined;
    }
    return field.value;
  };

  if (!isObj(config)) return ['配置根必须是对象'];

  rejectUnknownKeys(config, '', [
    'strategy', 'branches', 'prBase', 'mergeStrategy', 'backMerge',
    'deleteSourceBranchAfterMerge', 'policy', 'worktree', 'commit', 'strict', 'onMissingConfig'
  ]);
  checkField(config, '', 'strategy', '"gitflow" | "github-flow" | "trunk-based"', (v) => isString(v) && STRATEGIES.includes(v));

  const declaredBranches = new Set();
  const branches = checkField(config, '', 'branches', '对象', isObj);
  if (branches !== undefined) {
    rejectUnknownKeys(branches, 'branches', ['production', 'integration', 'featurePattern', 'releasePattern', 'hotfixPattern']);
    for (const role of ['production', 'integration']) {
      const arrPath = 'branches.' + role;
      const field = requireField(branches, 'branches', role);
      if (field.missing) continue;
      if (!Array.isArray(field.value)) {
        errors.push(arrPath + ' 必须是数组');
        continue;
      }
      field.value.forEach((item, index) => {
        const itemPath = arrPath + '[' + index + ']';
        if (!isObj(item)) {
          errors.push(itemPath + ' 必须是对象');
          return;
        }
        rejectUnknownKeys(item, itemPath, ['name', 'prOnly']);
        const name = checkField(item, itemPath, 'name', '非空字符串', (v) => typeof v === 'string' && v.length > 0);
        if (name !== undefined) declaredBranches.add(name);
        checkField(item, itemPath, 'prOnly', 'boolean', isBool);
      });
    }
    for (const patternKey of ['featurePattern', 'releasePattern', 'hotfixPattern']) {
      const pattern = checkField(branches, 'branches', patternKey, 'string', isString);
      if (pattern === undefined) continue;
      try {
        new RegExp(pattern);
      } catch (error) {
        errors.push('branches.' + patternKey + ' 不是合法正则：' + error.message);
      }
    }
  }

  const prBase = checkField(config, '', 'prBase', '对象', isObj);
  if (prBase !== undefined) {
    for (const key of Object.keys(prBase)) {
      const target = checkField(prBase, 'prBase', key, 'string', isString);
      if (target !== undefined && branches !== undefined && !declaredBranches.has(target)) {
        errors.push('prBase.' + key + ' 指向未声明的分支 "' + target + '"');
      }
    }
  }

  const mergeStrategy = checkField(config, '', 'mergeStrategy', '对象', isObj);
  if (mergeStrategy !== undefined) {
    const allowedText = MERGE_STRATEGIES.map((v) => '"' + v + '"').join(' | ');
    for (const key of Object.keys(mergeStrategy)) {
      checkField(mergeStrategy, 'mergeStrategy', key, allowedText, (v) => isString(v) && MERGE_STRATEGIES.includes(v));
    }
  }

  const backMerge = checkField(config, '', 'backMerge', '对象', isObj);
  if (backMerge !== undefined) {
    for (const key of Object.keys(backMerge)) {
      const name = 'backMerge.' + key;
      const value = backMerge[key];
      if (!Array.isArray(value)) {
        errors.push(name + ' 必须是字符串数组');
        continue;
      }
      value.forEach((item, index) => {
        if (typeof item !== 'string') {
          errors.push(name + '[' + index + '] 必须是 string');
          return;
        }
        if (branches !== undefined && !declaredBranches.has(item)) {
          errors.push(name + '[' + index + '] 指向未声明的分支 "' + item + '"');
        }
      });
    }
  }

  checkField(config, '', 'deleteSourceBranchAfterMerge', 'boolean', isBool);

  const policy = checkField(config, '', 'policy', '对象', isObj);
  if (policy !== undefined) {
    rejectUnknownKeys(policy, 'policy', ['adminBypass', 'allowForcePush', 'allowNoVerify']);
    for (const key of ['adminBypass', 'allowForcePush', 'allowNoVerify']) {
      checkField(policy, 'policy', key, 'boolean', isBool);
    }
  }

  const worktree = checkField(config, '', 'worktree', '对象', isObj);
  if (worktree !== undefined) {
    rejectUnknownKeys(worktree, 'worktree', ['requireCleanOnPr', 'requireCleanOnMerge', 'allowUntracked']);
    for (const key of ['requireCleanOnPr', 'requireCleanOnMerge', 'allowUntracked']) {
      checkField(worktree, 'worktree', key, 'boolean', isBool);
    }
  }

  const commit = checkField(config, '', 'commit', '对象', isObj);
  if (commit !== undefined) {
    rejectUnknownKeys(commit, 'commit', ['convention', 'headerMaxLength', 'forbidCoAuthoredBy']);
    checkField(commit, 'commit', 'convention', '"conventional"', (v) => v === 'conventional');
    checkField(commit, 'commit', 'headerMaxLength', '正整数', isPosInt);
    checkField(commit, 'commit', 'forbidCoAuthoredBy', 'boolean', isBool);
  }

  const strict = checkField(config, '', 'strict', 'boolean', isBool);

  const allowedMissing = ON_MISSING_VALUES.map((v) => '"' + v + '"').join(' | ');
  const missing = checkField(
    config,
    '',
    'onMissingConfig',
    allowedMissing,
    (v) => isString(v) && ON_MISSING_VALUES.includes(v)
  );
  if (strict === true && missing === 'infer') {
    errors.push('strict 为 true 时 onMissingConfig 不能是 "infer"');
  }

  return errors;
}

function getRepoRoot() {
  try {
    const root = execFileSync('git', ['rev-parse', '--show-toplevel'], {
      cwd: process.cwd(),
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe']
    }).trim();
    if (!root) throw new Error('empty repository root');
    return root;
  } catch (error) {
    throw new SetConfigError('当前目录不在 Git 仓库中，无法定位工作区配置；请进入仓库后重试，或使用 --global');
  }
}

function assertRegularFile(filePath, label) {
  let stat;
  try {
    stat = fs.statSync(filePath);
  } catch (error) {
    throw new SetConfigError('无法访问' + label + '：' + filePath + '（' + error.message + '）');
  }
  if (!stat.isFile()) throw new SetConfigError(label + '不是普通文件：' + filePath);
}

function readTextFile(filePath, label) {
  try {
    return fs.readFileSync(filePath, 'utf8');
  } catch (error) {
    throw new SetConfigError('读取' + label + '失败：' + filePath + '（' + error.message + '）');
  }
}

function writeAtomic(targetPath, content) {
  const dir = path.dirname(targetPath);
  const dirExisted = fs.existsSync(dir);
  const tmpPath = path.join(
    dir,
    '.' + path.basename(targetPath) + '.' + process.pid + '.' + Date.now() + '.' + Math.random().toString(16).slice(2) + '.tmp'
  );
  try {
    let mode = null;
    if (fs.existsSync(targetPath)) mode = fs.statSync(targetPath).mode & 0o777;
    fs.mkdirSync(dir, { recursive: true });
    const fd = fs.openSync(tmpPath, 'wx', mode === null ? 0o644 : mode);
    try {
      fs.writeFileSync(fd, content, { encoding: 'utf8' });
      fs.fsyncSync(fd);
    } finally {
      fs.closeSync(fd);
    }
    if (mode !== null) fs.chmodSync(tmpPath, mode);
    fs.renameSync(tmpPath, targetPath);
    try {
      const dirFd = fs.openSync(dir, 'r');
      try {
        fs.fsyncSync(dirFd);
      } finally {
        fs.closeSync(dirFd);
      }
    } catch (syncError) {
      // 目录 fsync 在部分平台不可用，忽略
    }
  } catch (error) {
    try {
      fs.rmSync(tmpPath, { force: true });
    } catch (cleanupError) {
      // 忽略清理失败，保留原始错误
    }
    if (!dirExisted) {
      try {
        fs.rmdirSync(dir);
      } catch (cleanupError) {
        // 目录非空或已被移除时忽略
      }
    }
    throw new SetConfigError('写入配置失败：' + targetPath + '（' + error.message + '）');
  }
}

function getGlobalConfigPath() {
  const home = process.env.HOME && process.env.HOME.length > 0 ? process.env.HOME : os.homedir();
  return path.join(home, '.z', 'z-git.jsonc');
}

function ensureGlobalConfig() {
  const globalConfigPath = getGlobalConfigPath();
  if (fs.existsSync(globalConfigPath)) {
    assertRegularFile(globalConfigPath, '全局配置文件');
    const existingText = readTextFile(globalConfigPath, '全局配置');
    const existingRoot = new JsoncParser(existingText).parse();
    const existingProblems = validateConfig(existingRoot.value);
    if (existingProblems.length > 0) {
      throw new SetConfigError('全局配置校验失败：\n- ' + existingProblems.join('\n- '));
    }
    return { path: globalConfigPath, created: false, source: null };
  }

  assertRegularFile(TEMPLATE_PATH, '内置模板');
  const templateText = readTextFile(TEMPLATE_PATH, '内置模板');
  const root = new JsoncParser(templateText).parse();
  const problems = validateConfig(root.value);
  if (problems.length > 0) {
    throw new SetConfigError('内置模板校验失败：\n- ' + problems.join('\n- '));
  }

  writeAtomic(globalConfigPath, templateText);
  return { path: globalConfigPath, created: true, source: TEMPLATE_PATH };
}

function run(argv) {
  const { isGlobal, assignments } = parseArgs(argv);
  const parsed = assignments.map((item) => ({
    rawPath: item.rawPath,
    segments: parsePath(item.rawPath),
    newValue: parseAssignmentValue(item.rawValue)
  }));

  const globalConfigPath = getGlobalConfigPath();
  const targetPath = isGlobal ? globalConfigPath : path.join(getRepoRoot(), '.z', 'z-git.jsonc');

  let sourceText;
  let initSource = null;
  if (fs.existsSync(targetPath)) {
    assertRegularFile(targetPath, '配置文件');
    sourceText = readTextFile(targetPath, '配置文件');
  } else {
    const sourcePath = !isGlobal && fs.existsSync(globalConfigPath) ? globalConfigPath : TEMPLATE_PATH;
    assertRegularFile(sourcePath, '初始化来源');
    sourceText = readTextFile(sourcePath, '初始化来源');
    initSource = sourcePath;
  }

  let nextText = sourceText;
  const modifications = [];
  for (const item of parsed) {
    const root = new JsoncParser(nextText).parse();
    const targetNode = resolveTarget(root, item.segments, item.rawPath);
    const newText = JSON.stringify(item.newValue);
    if (newText === undefined) throw new SetConfigError('无法序列化新值');
    modifications.push({ rawPath: item.rawPath, oldValue: targetNode.value, newValue: item.newValue });
    nextText = nextText.slice(0, targetNode.start) + newText + nextText.slice(targetNode.end);
  }
  const nextRoot = new JsoncParser(nextText).parse();
  const problems = validateConfig(nextRoot.value);
  if (problems.length > 0) {
    throw new SetConfigError('配置校验失败：\n- ' + problems.join('\n- '));
  }

  let globalInit = null;
  if (!isGlobal || initSource === TEMPLATE_PATH) {
    globalInit = ensureGlobalConfig();
    if (globalInit.created && !isGlobal && initSource === TEMPLATE_PATH) initSource = globalInit.path;
  }
  writeAtomic(targetPath, nextText);
  return { targetPath, initSource, modifications, globalInit };
}

function formatResult(result) {
  const lines = [];
  if (result.globalInit && result.globalInit.created) {
    lines.push('全局配置已初始化: ' + result.globalInit.path);
    lines.push('全局配置初始化来源: ' + result.globalInit.source);
  }
  lines.push('配置已更新: ' + result.targetPath);
  if (result.initSource !== null) lines.push('初始化来源: ' + result.initSource);
  for (const modification of result.modifications) {
    lines.push('修改路径: ' + modification.rawPath);
    lines.push('原值: ' + JSON.stringify(modification.oldValue));
    lines.push('新值: ' + JSON.stringify(modification.newValue));
  }
  return lines.join('\n');
}

const isMain =
  process.argv[1] !== undefined && path.resolve(process.argv[1]) === SCRIPT_PATH;

if (isMain) {
  try {
    const result = run(process.argv.slice(2));
    process.stdout.write(formatResult(result) + '\n');
  } catch (error) {
    const message =
      error instanceof SetConfigError
        ? error.message
        : '内部错误：' + (error && error.message ? error.message : String(error));
    process.stderr.write('z-git set 错误: ' + message + '\n');
    process.exitCode = 1;
  }
}

function parseJsonc(text) {
  return new JsoncParser(text).parse().value;
}

export { SetConfigError, ensureGlobalConfig, parseJsonc, validateConfig };
