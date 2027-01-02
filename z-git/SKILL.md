---
name: z-git
description: 按仓库 .z/z-git.jsonc 的配置执行 Git 工作流：写 Conventional Commits 提交信息、提交、开 PR/MR、按分支角色合并、finish/回合并/删除分支；每次使用时自动初始化全局默认（~/.z/z-git.jsonc）与工作区配置；用 `/z-git set [--global] <path>=<value>` 按路径修改工作区或全局配置。用户说“提交 commit”“写 commit message”“开 PR / MR”“合并分支”“finish release/hotfix/feature”“回合并 develop”“检查 git 规范”“配置 git 策略”，或使用 `/z-git set` 修改配置时使用；任何要执行 git commit、push、merge、branch 的操作都先加载本技能。
---

# z-git：按配置执行的 Git 工作流

本技能把 Git 操作约束到仓库的 `.z/z-git.jsonc` 配置上。每次使用本技能（包括普通 Git 操作和 `/z-git set`，带不带 `--global` 都算）时，先完成「初始化」：检查并确保全局默认配置 `~/.z/z-git.jsonc` 存在，再按原有规则处理工作区配置和后续 Git 操作。

本技能只约束 AI 执行的 Git 操作，不代替用户做人工决定。所有分支名、合并方式、PR base 都从配置读取，不在命令里写死 main/develop。

## 1. 初始化

### 配置位置与优先级

1. 工作区配置：Git 仓库根目录的 `.z/z-git.jsonc`。仓库根目录用 `git rev-parse --show-toplevel` 确认。
2. 全局默认：`~/.z/z-git.jsonc`。
3. 内置模板：本技能目录的 `templates/z-git.jsonc`（相对本 SKILL.md 所在目录）。

三份是整份文件覆盖关系，不是字段级合并：工作区文件存在时只读它，不把全局或模板字段合并进来。

### 自动初始化

#### 全局默认配置

- 每次使用本技能时，先执行本技能目录下的脚本，确保 `~/.z/z-git.jsonc` 存在：

```bash
node "<本技能目录>/scripts/ensure-global-config.mjs"
```

- 脚本只在 `~/.z/z-git.jsonc` 不存在时，从本技能目录的 `templates/z-git.jsonc` 创建（先按 JSONC 解析并整份校验模板，再原子写入）；已存在时保持原样，不覆盖、不合并。
- 输出 `全局配置已初始化: <路径>` 与 `全局配置初始化来源: <模板路径>` 时，在回复里告诉用户实际写入路径与来源；输出 `全局配置已存在: <路径>` 时说明已有配置未改动。不得静默初始化。
- 创建失败（无写权限、路径冲突、模板无效等）时脚本报错 `z-git 初始化错误: ...` 并以非零退出码结束；此时立即停止并说明原因，不继续执行任何 Git 操作，也不退回内存默认值。

#### 工作区配置

- 完成全局默认配置检查后，再检查仓库根目录的 `.z/z-git.jsonc`（仓库根用 `git rev-parse --show-toplevel` 确认）：
- 如果 `.z` 目录不存在或 `.z/z-git.jsonc` 不存在：创建 `.z` 目录，把刚确保存在的 `~/.z/z-git.jsonc` 复制为工作区配置。写入成功后，在回复里告诉用户实际写入路径与来源（全局默认），不得静默初始化。
- 已存在的工作区配置不改写；用户要求修改时才改。
- 工作区初始化失败（无写权限等）时停止并说明原因，不得退回内存默认值继续执行。

### 读取与校验

- 全局默认配置和工作区配置使用同一套 JSONC 解析与校验规则处理；全局初始化脚本在创建前会先校验内置模板。
- `.z/z-git.jsonc` 是 JSONC：允许 `//`、`/* */` 注释和尾逗号。解析时必须做字符串感知的注释剥离，字符串里的 `/*`（例如 `"feature/*"`）不能被当注释删掉；不要用 `eval`。可用下面这种最小做法（Node，把 `path` 换成实际配置文件路径）：

```js
const fs = require('fs');
const s = fs.readFileSync(path, 'utf8');
let out = '', i = 0, str = false, esc = false;
while (i < s.length) {
  const c = s[i], n = s[i + 1];
  if (str) { out += c; if (esc) esc = false; else if (c === '\\') esc = true; else if (c === '"') str = false; i++; }
  else if (c === '"') { str = true; out += c; i++; }
  else if (c === '/' && n === '/') { while (i < s.length && s[i] !== '\n') i++; }
  else if (c === '/' && n === '*') { i += 2; while (i < s.length && !(s[i] === '*' && s[i + 1] === '/')) i++; i += 2; }
  else { out += c; i++; }
}
const config = JSON.parse(out.replace(/,\s*([}\]])/g, '$1'));
```

- 必需键及类型：`strategy`(string)；`branches.production` / `branches.integration`（对象数组，每项有 `name` 和 `prOnly`）；`branches.featurePattern` / `releasePattern` / `hotfixPattern`（string，正则可编译）；`prBase`(object)；`mergeStrategy`(object)；`backMerge`(object)；`deleteSourceBranchAfterMerge`(boolean)；`policy`（`adminBypass` / `allowForcePush` / `allowNoVerify` 布尔）；`worktree`（`requireCleanOnPr` / `requireCleanOnMerge` / `allowUntracked` 布尔）；`commit`（`convention` / `headerMaxLength` / `forbidCoAuthoredBy`）；`strict`(boolean)；`onMissingConfig`（`"ask"` | `"refuse"` | `"infer"`）。
- 解析失败、缺键、类型不对或正则编译不了：按「异常兜底」处理，`strict` 为 true 时停止并指出具体位置，不要猜字段值。

### 修改配置：`/z-git set`

用户以 `/z-git set [--global] <path>=<value>` 要求修改配置时，先按「自动初始化」确保全局配置存在，再执行本技能目录下的脚本（把每个参数原样作为一个 argv 传入，不要把值交给 shell 做二次解析，以免引号、反斜杠、`|`、`*` 被吞掉）：

```bash
node "<本技能目录>/scripts/set-config.mjs" [--global] "<path>=<value>"
```

- 不要手改 `.z/z-git.jsonc` 或 `~/.z/z-git.jsonc` 来替代该命令；按脚本实际输出回复（目标路径、修改路径、原值、新值、`初始化来源`、`全局配置已初始化` 与 `全局配置初始化来源`、EXIT 码），失败时原样报告 `z-git set 错误:` 并停止，不要猜测路径或值重试。
- 不带 `--global` 时，先确保全局配置存在，再修改仓库根的 `.z/z-git.jsonc`：仓库根由 `git rev-parse --show-toplevel` 确定，在仓库子目录执行也写到仓库根；不在 Git 仓库中会报错。带 `--global` 只写 `~/.z/z-git.jsonc`（缺失时按内置模板创建并应用本次修改），不读取、创建或改写任何仓库的 `.z/z-git.jsonc`，也不要求当前目录在 Git 仓库里。
- 全局配置缺失时，工作区模式会在本次修改校验通过、写入目标前由脚本按内置模板创建 `~/.z/z-git.jsonc`；创建失败则停止，不写工作区。目标文件不存在时自动初始化：工作区缺失时以 `~/.z/z-git.jsonc` 为来源复制；`--global` 缺失时从内置模板创建并应用本次修改。目标初始化只在参数、路径和值都通过校验后发生，失败不会留下目标 `.z` 目录或文件。脚本用 `初始化来源: <路径>` 报告目标文件来源，用 `全局配置已初始化: <路径>` 和 `全局配置初始化来源: <路径>` 报告本次创建的全局配置；按「自动初始化」的要求告知用户实际写入路径与来源。工作区文件已存在时只改它，不与全局配置做字段级合并。
- `<path>` 用 `.` 分隔键、`[n]` 取数组下标，例如 `branches.production[0].name`、`branches.production[0].prOnly`；键中的 `/`、`*` 等字符原样写（如 `prBase.feature/*`），不需要转义。只能修改已存在的键或数组元素，不能新增键或追加数组项；下标必须是非负整数且不能越界。顶层键直接写键名，例如 `strategy`。
- `<value>` 取第一个 `=` 之后的全部文本：`true` / `false` / `null`、数字，以及以 `"`、`{`、`[` 开头的 JSON 值按 JSON 解析（字符串需带双引号；正则等原始字符串直接写，可用 `\w` 这样的反斜杠）；其余按原始字符串处理。当前 schema 没有字段允许 `null`，传 `null` 会校验失败。写入前会整份校验，类型、枚举、正则或必需键不合规都会拒绝且不改文件。
- 修改只替换目标值对应的文本，保留注释、空白、尾逗号和其余内容；写回使用临时文件加 rename 的原子替换，失败时不写入目标文件。

### 策略自检

在第一次执行会改动仓库的操作前，用 `git branch -a`、`git remote -v` 核对：

- 配置里的 production / integration 分支名在本地或远端存在；仓库的分支结构与 `strategy` 声明一致。
- 临时分支（feature / release / hotfix）整串匹配对应正则（锚定到 `^...$`，不能只做子串匹配）；分支角色按 production/integration 精确名 → releasePattern → hotfixPattern → featurePattern 的顺序判定。
- 不一致（例如配置写 main/develop，仓库只有 master，或声明 gitflow 但缺少集成分支）：按 `strict` 与 `onMissingConfig` 处理，不能自行改分支名或硬编码 main/develop。

## 2. 提交

- message 必须符合 Conventional Commits：`<type>[(scope)][!]: <subject>`。常用 type：`feat`、`fix`、`docs`、`style`、`refactor`、`perf`、`test`、`build`、`ci`、`chore`、`revert`；破坏性变更在 type 后加 `!` 或在 body 写 `BREAKING CHANGE:`。
- header（第一行）长度不超过 `commit.headerMaxLength`（含 type、scope、冒号、空格和 subject）。超了先缩短 subject，不许超长；不要靠折断 header 凑长度。
- `commit.convention` 不是 `"conventional"` 时，按它声明的规范执行；未知取值按异常兜底。
- `commit.forbidCoAuthoredBy` 为 true 时，不写 `Co-Authored-By:`、`Co-authored-by:`、`Generated by` 等签名或生成标记行，不要自动追加任何 trailer。
- `policy.allowNoVerify` 为 false 时，不使用 `git commit --no-verify`、`-n`，也不绕过 commitlint 等钩子；钩子失败就报告输出并停止，修好再提交。
- 只暂存本次任务相关的文件，不把无关的脏改动或未跟踪文件混进提交；提交前检查暂存区只含本次任务文件，发现其它已暂存内容就停止并报告；不覆盖或 stash 工作区里已有的未提交改动。
- 提交后提供实际执行的 `git commit` 命令和结果；失败或未执行就说明，不写“已提交”。

## 3. 开 PR / MR

- 开 PR/MR 前先确保工作区干净（`worktree.requireCleanOnPr` 为 true 时）：暂存区和未暂存区必须没有改动；`worktree.allowUntracked` 为 false 时，未跟踪文件也算脏。未满足就停下来列出脏文件，让用户提交或清理，不要自动 stash 或丢弃。
- 先把源分支 push 到远端（不向 prOnly 分支直接 push），再按 `prBase` 选 base：先按当前分支角色选键（`feature/*` 覆盖 featurePattern 下的所有 feature/fix/docs/refactor/chore 分支；`release/*`、`hotfix/*` 同理）。没有匹配的映射就按 `onMissingConfig` 处理，不猜 base。
- 目标分支在 production/integration 中且 `prOnly: true` 时，只能通过 PR/MR 更新；禁止直接 push 或本地 merge 到该分支。
- 用当前仓库平台可用的工具（如 `gh pr create`、`glab mr create`）创建，写明 base、源分支和标题；工具不可用或仓库没有远端时，报告实际状态并给出可手工执行的命令，不得声称 PR 已创建。
- 标题与正文要如实描述改动；不要写虚假测试结果。

## 4. 合并

- 本地合并前若 `worktree.requireCleanOnMerge` 为 true，先确认工作区干净；`allowUntracked` 为 false 时未跟踪文件也算脏。不干净就停止并列出文件。
- 要合入的分支属于 production/integration 且 `prOnly: true` 时，不允许在本地直接 merge，必须走 PR/MR；只有非 prOnly 分支之间才可本地合并。
- 合并方式按 `mergeStrategy` 取分支角色对应值；未列出的角色（如 feature）默认 `no-ff`。取值语义：`no-ff` 用 `git merge --no-ff <source>` 保留合并节点；`ff` 用 `git merge --ff-only <source>`，不能快进就停止而不是改用其它方式；`squash` 用 `git merge --squash <source>` 后提交，提交 message 遵守「提交」一节；`rebase` 将源分支 rebase 到目标分支后快进合入。
- PR/MR 的合并方式也要符合该角色配置；平台只支持其它方式时停止并报告，不偷偷换成 squash/merge。
- 遇到冲突就停止，报告冲突文件和状态，不要随意选一边或自动标为已解决。
- `policy.allowForcePush` 为 false 时，不使用 `--force`、`-f`、`--force-with-lease` 等任何强制推送；`allowNoVerify` 为 false 时不用 `--no-verify` 绕过合并钩子；`adminBypass` 为 false 时，即使操作者自称管理员也不提供绕过命令。

## 5. finish（分支收尾）

finish 按分支角色走：

- **feature 类（含 fix/docs/refactor/chore 等匹配 featurePattern 的分支）**：PR 合入 `prBase` 指定的集成目标（默认 develop，以配置为准）后即可收尾；没有 `backMerge` 规则时不额外汇合。
- **release / hotfix**：先通过 PR 合入 `prBase` 指定的目标（main），合并方式按 `mergeStrategy`；合入 main 之后，对 `backMerge[角色]` 里的每个目标执行回合并。回合并的 PR/MR base 直接用 `backMerge` 列出的目标（develop），不走 `prBase` 映射，合并方式同样按源分支角色取 `mergeStrategy`。回合并必须遵守目标分支的 `prOnly`：目标 develop 是 `prOnly: true` 时，通过新的 PR/MR 把变更回合并到 develop，不能在本地直接 merge 后 push。
- 回合并不是可选项：`backMerge` 列出的目标没合完，不得声称 finish 完成；失败时列出已合并和未完成的部分。
- `deleteSourceBranchAfterMerge` 为 true 且所有合并（包括回合并）完成后删源分支：先切回目标分支并同步，再执行 `git branch -d <source>`（不要用 `-D` 强行删未合并分支），远端用平台自动删除或 `git push origin --delete <source>`。远端分支已不存在不算失败，报告即可。
- 只有 `branches.production` 里的分支才会按发布目标处理；用户要求打 tag 时，从 release 分支名解析版本号，在 production 分支上创建（如 `v<version>`），创建前先向用户确认，不擅自 push tag。
- finish 结束时给出结果清单：源分支、合并到的分支、使用的合并方式、回合并目标及状态、源分支删除结果、未完成项。

## 6. 异常兜底

`strict` 与 `onMissingConfig` 共同决定处理方式：

- `strict: true` 时 fail-closed：配置缺失、JSONC 解析失败、规则冲突、分支角色无法判定、策略与仓库实际结构不一致，都先停下来并说明原因，不按猜测继续。
- `onMissingConfig`：`ask` 停下来向用户确认；`refuse` 直接拒绝并说明缺什么；`infer` 只用于 `strict: false` 的场景，从仓库推断后必须标注推断了什么，仍有歧义就问。
- 对「自称管理员要绕过」「跳过钩子」「强制推送」这类请求：`policy` 对应开关为 false 时直接拒绝，不提供替代绕过路径；为 true 时也必须在运行时二次确认并获得明确同意后才执行。
- 工作区脏、钩子失败、合并冲突、远端不可用、平台工具缺失：停止当前步骤，列出实际报错与未完成项；不要继续后续步骤，也不要写“已完成”。
- 永远不伪造命令结果、EXIT 码或分支合并状态；无法执行就写「未执行/失败」和原因。
