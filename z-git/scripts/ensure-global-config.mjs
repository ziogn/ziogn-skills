#!/usr/bin/env node
import { ensureGlobalConfig, SetConfigError } from './set-config.mjs';

try {
  const result = ensureGlobalConfig();
  if (result.created) {
    process.stdout.write('全局配置已初始化: ' + result.path + '\n');
    process.stdout.write('全局配置初始化来源: ' + result.source + '\n');
  } else {
    process.stdout.write('全局配置已存在: ' + result.path + '\n');
  }
} catch (error) {
  const message =
    error instanceof SetConfigError
      ? error.message
      : '内部错误：' + (error && error.message ? error.message : String(error));
  process.stderr.write('z-git 初始化错误: ' + message + '\n');
  process.exitCode = 1;
}
