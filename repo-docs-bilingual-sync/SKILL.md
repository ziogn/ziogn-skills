---
name: repo-docs-bilingual-sync
description: "把仓库里的英文 Markdown 文档对照当前源码与 man 页核对修正，再为这些文档新增对应的简体中文版并加上中英文切换链接，同时校验相对链接、页内锚点（支持 CJK 标题）与代码块一致性；用户说「更新仓库文档、补中文文档」「英文文档和源码对不上」「给仓库加简体中文 README/docs」「中英双语文档同步」时使用。"
---

# 仓库文档双语同步

对整仓英文 Markdown 做「取证 → 修订 → 并行翻译 → 中文新增 → 自动校验」的完整流程。适用于功能、配置与文档已经对不上、需要一次性对齐并补简体中文版的仓库。

**不在范围内**：修改源码、man 页、构建脚本或配置；翻译代码和命令字符串；为未纳入中文化范围的文档新增中文版或语言切换链接；**核对、翻译或加语言切换链接技能文档**（`SKILL.md` 及其技能包内文档，如 `references/`、`agents/`、技能自带的 `README.md`）。

## Steps

1. **盘点全部 Markdown**（不要凭记忆改）。先枚举再逐个通读，长文件分段读完：
   - `tools.glob({ pattern: "**/*.md" })`
   - `tools.glob({ pattern: "docs/**" })`
   - 对清单里每个文件 `tools.read({ file_path: "…" })`。
   - 排除技能文档：位于含 `SKILL.md` 的技能目录（及其子目录）内的 `.md` 文件一律不纳入核对、翻译和语言切换链接范围；只有仓库普通文档（如根 `README.md`、`docs/**`）参与。
2. **对照源码与 man 页取证**。对每一条准备改动的功能性描述（功能是否存在、分类数量、安装路径、配置键表与默认值、man 页行号、快捷键、测试与 CI 行为），在 `src/`、`man/`、`CMakeLists.txt` 等位置 grep 验证，保留文件与行号：
   - `tools.grep({ pattern: "…", path: "src" })`
   - `tools.grep({ pattern: "…", include: "CMakeLists.txt" })`
   - 引用 man 页行号时用 `sed -n '19,135p' man/<page> | nl -ba -v19` 保持真实行号。
   - 仓库里查不到的值（账号名、发布地址、URL 等）**保留占位符并标「未获取」**，不编造。
3. **划定范围**。列出英文修订文件与中文新增文件；同时明确**不进入中文化范围**的文档（技能文档、打包、发布、安全等）。这些文档不加任何语言切换链接，也不新增中文版。
4. **签分支、建任务树**。确认工作区状态后从主干签出文档分支：
   - `git status --porcelain && git branch --show-current && git log --oneline -3`
   - `git checkout -b docs/<slug> main`
   - `tools.timeline_tree({ action: "start", title: "…文档更新与中文化" })`
   - `tools.timeline_tasks({ tree: "<tree-id>", tasks: [{ id: "p1", parent: null, title: "阶段一：核对并修正英文文档", weight: 2 }, { id: "en-a", parent: "p1", title: "A 组：<file1>、<file2>" }, { id: "en-b", parent: "p1", title: "B 组：<file3>" }, { id: "en-c", parent: "p1", title: "C 组：<file4>" }] })`
   - 任务**按文件分组**，同一个文件不得跨组切开。
5. **推进任务时只动叶子**。用 `tools.timeline_tasks` 只给 `en-a`/`en-b`/`en-c` 等叶子写 `status`/`note`/`details`；给父组写状态会报错 `Group … derives progress and status from children. Keep the group; retry with state changes only on its leaves.`，组进度由子任务自动推导。
6. **并行派发英文子代理**。每组一个子代理（命名 `en-a`/`en-b`/`en-c`），prompt 必须写明：
   - 仓库路径、已签出分支、本组文件清单（互不重叠）；
   - **只允许修改自己名下文件**，绝对不碰其他文件、代码、man 页、打包脚本、CMakeLists.txt 或配置；不要 `git commit`；
   - 每条功能性修改给出源码/man 页证据（路径与行号）；查不到的值保留占位并标「未获取」；
   - 中文链接目标（如 `README.zh-CN.md`、`docs/zh-CN/*.md`）下一阶段才会出现，暂不存在属正常；
   - 范围外文档不加语言切换链接；英文文件顶部加 `**English** | [简体中文](<中文文件相对路径>)`。
   - 完整模板见 [references/subagent-prompts.md](references/subagent-prompts.md)。
7. **英文定稿复核**。所有英文子代理结束后，逐组 `git diff -- <文件…>` 复核：无越界改动、无编造、每条修改与证据一致，再进入中文阶段。英文没定稿前不要开始翻译。
8. **翻译前先固定跨文档共享标题**。开始翻译前确定会被其他文档引用的中文标题（例如 README.zh-CN.md 的「初始设置」「合成器支持」「许可证」），把精确锚点写法（如 `../../README.zh-CN.md#初始设置`）写进发给每个翻译子代理的 prompt，不要等各译文自己命名。锚点规则：标题转小写、空格转 `-`、去掉标点、保留汉字。
9. **并行派发中文子代理**。按文件互不重叠分 `zh-d`/`zh-e`/`zh-f` 组。每个新增中文文件必须满足：
   - 开头沿用英文文件的 SPDX 头（`<!-- SPDX-FileCopyrightText: … -->` 与 `SPDX-License-Identifier: …`）；
   - 语言切换链接回指英文原文（`[English](<英文文件路径>) | **简体中文**`），以及一行 `译自 <英文文件>`；
   - 正文相对链接改指对应中文文件（`docs/zh-CN/…`），跨文档锚点使用第 8 步约定的标题；
   - 代码块与英文版一致：围栏数量相同、代码块内出现的 URL 列表完全相同（命令、路径、URL 不翻译）；
   - 英文里标「未获取」的占位在中文里同样保留。
   - 英文侧同步补上切换到中文的链接。
10. **合并自检并修复**。运行随技能打包的校验脚本：
    - `python3 <skill_dir>/scripts/check_docs.py --root .`
    - 若输出 `BAD LINKS` 中是英文版既有悬空锚点（例如 `README.md` 里的 `#theming` 指向不存在的标题），改成当前正确锚点（如 `#configuring-it`），并在交付汇报中说明；改后重跑脚本直到退出码 0。
11. **收尾核对**：见 Verification 的清单。
12. **交付汇报**：按清单给出英文改动文件与新增中文文件的完整路径、主要修正项（文件:行号）、自检结果；未安装的工具（如 `reuse lint`）如实写「未验证」。

`scripts/check_docs.py` 做三件事：检查全部内联相对链接与 `#anchor`（CJK 标题按 GitHub slug 规则解析，也识别 `<a id="…">`，外链与站点绝对路径跳过）；自动配对 `NAME.zh-CN.md` ↔ `NAME.md` 与 `<dir>/zh-CN/NAME.md` ↔ `<dir>/NAME.md` 比较代码围栏数量和代码块内 URL 集合；全部通过时退出码 0 且输出不含 `BAD LINKS`。中文文件布局不同时用 `--pair EN文件:ZH文件` 显式指定。

## Pitfalls

- **不取证就改**：凭记忆改分类数量、键表、安装路径或默认值。必须 grep 源码/man 页并在汇报里带行号。
- **编造缺证据的值**：账号名、发布地址、仓库 URL 查不到时保留占位并标「未获取」，不要猜。
- **给任务组写状态**：`timeline_tasks` 给父组写状态会报 `Group … derives progress and status from children`；只更新叶子。
- **各自翻译共享标题**：跨文档锚点会漂移。翻译前固定共享标题并下发锚点写法（步骤 8）。
- **手写锚点正则**：临场拼正则会写错分组（如抛出 `IndexError: no such group`）或漏掉 CJK 字符。直接用 `scripts/check_docs.py`，它保留 `\u4e00-\u9fff`、空格转 `-`、去标点。
- **run_code 里嵌套引号**：把多行 shell 拼进带引号的字符串会报 `Expected ',', got 'ident'`。改用字符串数组 `[...].join("\n")` 或模板字符串，复杂校验用 `python3 - <<'PY'` heredoc，并注意模板字符串里反斜杠的转义。
- **范围外文档被加链接**：打包、发布、安全等不翻译的文档加了语言切换链接会指向不存在的文件。派发时明确列出这些文件。
 - **作用于技能文档**：技能文档（`SKILL.md` 及技能包内文档）不在本技能适用范围，不得修改英文原文、新增 `.zh-CN.md` 或加语言切换链接。派发前按路径排除所有含 `SKILL.md` 的目录。
- **改完不重跑**：修一个锚点或改一个文件后必须重跑全量校验，并确认 `git status --porcelain` 只有预期文件（临时脚本、构建产物不要留在仓库里）。
- **脚本覆盖范围**：`check_docs.py` 只检查内联 `[文本](目标)` 链接与 ATX 标题（`#` 开头）/`<a id>` 锚点；引用式链接、Setext 标题不在检查范围，遇到时人工补查。

## Verification

按顺序执行并在汇报里贴结果（`<skill_dir>` 换成当前技能目录的绝对路径；脚本可复制到 `/tmp` 执行，但不要留在仓库里）：

```bash
git diff --check; echo "EXIT:$?"
python3 <skill_dir>/scripts/check_docs.py --root .
git status --porcelain
for f in README.zh-CN.md CONTRIBUTING.zh-CN.md docs/zh-CN/portal-routing.md; do
  grep -q "SPDX-License-Identifier" "$f" && echo "SPDX OK $f" || echo "SPDX MISSING $f"
done
```

- `git diff --check` 退出码为 0（无尾随空白或冲突标记）。
- 校验脚本退出码 0，输出包含 `link/anchor check: OK (...)`，**不含 `BAD LINKS`**；每个中英文配对行显示 `fences N/N, urls equal=True [OK]`。示例中的 `for f` 列表替换为实际新增的中文文件清单。
- 每个新增中文文件都有 SPDX 头、`[English](…)` 切换链接、`译自 …` 说明；含义相同的英文文件顶部有 `[简体中文](…)` 链接。
- `git status --porcelain` 只包含预期的英文修订（`M`）和新增中文文件（`??`），没有临时脚本、构建产物；范围外文档未被改动、未加链接。
 - 技能文档（含 `SKILL.md` 的技能目录内所有文档）未被改动，未新增中文版，未加语言切换链接。
- 悬空锚点修复（如 `#theming` → `#configuring-it`）已在汇报中说明。
- `reuse lint` 等未安装的工具写「未验证」，不要假定通过。
