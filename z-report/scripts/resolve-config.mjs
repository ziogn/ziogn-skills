#!/usr/bin/env node
// z-report 配置解析与存储位置匹配（仅使用 Node 内置模块）
import { existsSync, readFileSync, realpathSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const skillRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const defaultConfigPath = path.join(skillRoot, 'config', 'config.json');
const SUPPORTED = new Set(['markdown', 'html']);
const FORMAT_EXT = { markdown: 'markdown', html: 'html' };

function fail(message) {
  process.stderr.write('resolve-config: ' + message + '\n');
  process.exit(1);
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function readJson(file) {
  let text;
  try {
    text = readFileSync(file, 'utf8');
  } catch (err) {
    fail('读取失败 ' + file + ': ' + err.message);
  }
  try {
    return JSON.parse(text);
  } catch (err) {
    fail('JSON 解析失败 ' + file + ': ' + err.message);
  }
}

function mergeConfigList(base, incoming) {
  const order = [];
  const byKey = new Map();
  for (const item of [...base, ...incoming]) {
    if (!isPlainObject(item) || typeof item.key !== 'string') continue;
    if (!byKey.has(item.key)) order.push(item.key);
    byKey.set(item.key, item);
  }
  return order.map((key) => byKey.get(key));
}

function mergeInto(target, source) {
  for (const [key, value] of Object.entries(source)) {
    if (key === 'config' && Array.isArray(value)) {
      target.config = mergeConfigList(Array.isArray(target.config) ? target.config : [], value);
    } else if (key === 'storageLocation' && isPlainObject(value)) {
      target.storageLocation = { ...(isPlainObject(target.storageLocation) ? target.storageLocation : {}), ...value };
    } else {
      target[key] = value;
    }
  }
}

function resolveFile(file, stack, cache) {
  const real = realpathSync(file);
  if (stack.includes(real)) {
    fail('循环引用: ' + [...stack, real].join(' -> '));
  }
  if (cache.has(real)) return structuredClone(cache.get(real));
  const data = readJson(real);
  stack.push(real);
  const merged = {};
  for (const field of ['apiPath', 'storagePath']) {
    if (typeof data[field] !== 'string') continue;
    const included = path.resolve(path.dirname(real), data[field]);
    if (!existsSync(included)) fail('include 文件不存在: ' + included + '（来自 ' + real + '）');
    mergeInto(merged, resolveFile(included, stack, cache));
  }
  const own = { ...data };
  delete own.apiPath;
  delete own.storagePath;
  mergeInto(merged, own);
  stack.pop();
  cache.set(real, structuredClone(merged));
  return merged;
}

function resolveConfig(configPath) {
  const abs = path.resolve(configPath);
  if (!existsSync(abs)) fail('配置文件不存在: ' + abs);
  return resolveFile(abs, [], new Map());
}

function placeholdersOf(text) {
  const names = new Set();
  for (const match of text.matchAll(/\{\{([^{}]+)\}\}/g)) names.add(match[1].trim());
  return [...names].sort();
}

function parseArgs(args) {
  const positional = [];
  const flags = {};
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg.startsWith('--')) {
      const eq = arg.indexOf('=');
      if (eq > 0) {
        flags[arg.slice(2, eq)] = arg.slice(eq + 1);
      } else if (i + 1 < args.length && !args[i + 1].startsWith('--')) {
        flags[arg.slice(2)] = args[(i += 1)];
      } else {
        flags[arg.slice(2)] = true;
      }
    } else {
      positional.push(arg);
    }
  }
  return { positional, flags };
}

function runCheck(configPath) {
  const problems = [];
  const config = resolveConfig(configPath);
  const list = Array.isArray(config.config) ? config.config : [];
  for (const item of list) {
    if (!isPlainObject(item) || typeof item.key !== 'string' || !item.key) {
      problems.push('config 项缺少 key: ' + JSON.stringify(item));
      continue;
    }
    const types = Array.isArray(item.supportFileType) ? item.supportFileType : [];
    if (types.length === 0) problems.push('key「' + item.key + '」没有 supportFileType');
    for (const type of types) {
      if (!SUPPORTED.has(type)) {
        problems.push('key「' + item.key + '」的 supportFileType「' + type + '」不在 markdown / html 白名单');
        continue;
      }
      const file = path.join(skillRoot, 'templates', item.key + '.' + FORMAT_EXT[type]);
      if (!existsSync(file)) problems.push('key「' + item.key + '」的 ' + type + ' 模板缺失: ' + path.relative(skillRoot, file));
    }
    const htmlTpl = path.join(skillRoot, 'templates', item.key + '.html');
    const mdTpl = path.join(skillRoot, 'templates', item.key + '.markdown');
    if (existsSync(htmlTpl) && existsSync(mdTpl)) {
      const a = placeholdersOf(readFileSync(htmlTpl, 'utf8'));
      const b = placeholdersOf(readFileSync(mdTpl, 'utf8'));
      if (JSON.stringify(a) !== JSON.stringify(b)) {
        problems.push('key「' + item.key + '」html 与 markdown 模板占位符集合不一致: 仅 html [' + a.filter((x) => !b.includes(x)).join(', ') + ']，仅 markdown [' + b.filter((x) => !a.includes(x)).join(', ') + ']');
      }
    }
  }
  const storage = isPlainObject(config.storageLocation) ? config.storageLocation : {};
  for (const key of Object.keys(storage)) {
    if (!path.isAbsolute(key)) problems.push('storageLocation 键不是绝对路径: ' + key);
    else if (!existsSync(key)) problems.push('storageLocation 键路径不存在: ' + key);
  }
  const baseFile = path.join(skillRoot, 'templates', '_base.css');
  if (!existsSync(baseFile)) {
    problems.push('缺少 templates/_base.css');
  } else {
    const base = readFileSync(baseFile, 'utf8').trim();
    for (const item of list) {
      if (!isPlainObject(item) || typeof item.key !== 'string') continue;
      const htmlTpl = path.join(skillRoot, 'templates', item.key + '.html');
      if (!existsSync(htmlTpl)) continue;
      const html = readFileSync(htmlTpl, 'utf8');
      if (!html.includes(base)) problems.push('HTML 模板 ' + item.key + '.html 未内联 templates/_base.css 全文');
    }
  }
  if (problems.length > 0) {
    for (const problem of problems) process.stderr.write('问题: ' + problem + '\n');
    process.exit(1);
  }
  process.stdout.write('check 通过：' + list.length + ' 个 key，配置、模板与 _base.css 一致\n');
}

function runMatchStorage(workspace, configPath, skillDir) {
  const config = resolveConfig(configPath);
  const storage = isPlainObject(config.storageLocation) ? config.storageLocation : {};
  const ws = path.resolve(workspace || process.cwd());
  if (!existsSync(ws)) fail('工作区目录不存在: ' + ws);
  const realWs = realpathSync(ws);
  let best = null;
  for (const key of Object.keys(storage)) {
    if (!path.isAbsolute(key)) fail('storageLocation 键不是绝对路径: ' + key);
    if (!existsSync(key)) fail('storageLocation 键路径不存在: ' + key);
    const realKey = realpathSync(key);
    const hit = realWs === realKey || realWs.startsWith(realKey + path.sep);
    if (hit && (best === null || realKey.length > best.realKey.length)) best = { key, realKey };
  }
  if (best) {
    const targetDir = path.resolve(realWs, storage[best.key]);
    process.stdout.write(JSON.stringify({ matchedKey: best.key, workspace: realWs, targetDir, fallback: false }, null, 2) + '\n');
  } else {
    const targetDir = path.join(path.resolve(skillDir || skillRoot), 'reports');
    process.stdout.write(JSON.stringify({ matchedKey: null, workspace: realWs, targetDir, fallback: true }, null, 2) + '\n');
  }
}

const [command, ...rest] = process.argv.slice(2);
const { positional, flags } = parseArgs(rest);

if (command === 'resolve') {
  const configPath = flags.config || positional[0] || defaultConfigPath;
  process.stdout.write(JSON.stringify(resolveConfig(configPath), null, 2) + '\n');
} else if (command === 'check') {
  runCheck(flags.config || positional[0] || defaultConfigPath);
} else if (command === 'match-storage') {
  const workspace = positional[0] || flags.workspace || process.cwd();
  runMatchStorage(workspace, flags.config || defaultConfigPath, flags['skill-dir'] || skillRoot);
} else {
  process.stderr.write('用法: node resolve-config.mjs <resolve|check|match-storage> [参数]\n');
  process.exit(1);
}
