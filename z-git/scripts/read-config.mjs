#!/usr/bin/env node
import fs from 'node:fs';
import { parseJsonc, validateConfig, SetConfigError } from './set-config.mjs';

const USAGE = '用法: node read-config.mjs <配置文件路径>';

function main(argv) {
  if (argv.length !== 1 || argv[0].startsWith('--')) {
    throw new SetConfigError(USAGE);
  }
  const filePath = argv[0];
  let text;
  try {
    text = fs.readFileSync(filePath, 'utf8');
  } catch (error) {
    throw new SetConfigError('无法读取配置文件：' + filePath + '（' + error.message + '）');
  }
  const config = parseJsonc(text);
  const problems = validateConfig(config);
  if (problems.length > 0) {
    throw new SetConfigError('配置校验失败：\n- ' + problems.join('\n- '));
  }
  return config;
}

try {
  const config = main(process.argv.slice(2));
  process.stdout.write(JSON.stringify(config, null, 2) + '\n');
} catch (error) {
  const message =
    error instanceof SetConfigError
      ? error.message
      : '内部错误：' + (error && error.message ? error.message : String(error));
  process.stderr.write('z-git 配置读取错误: ' + message + '\n');
  process.exitCode = 1;
}

