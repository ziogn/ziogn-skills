---
name: z-report
description: 按模板生成格式统一的 Markdown / HTML 报告，并支持新增、修改报告模板（addTemplate）。当用户说「生成报告」「出个报告」「按模板出 html 报告」「新增报告模板」「加一个报告模板」「修改报告模板」「改一下 xx 模板」「覆盖模板」，或输入 `/z-report {报告名} - 任务描述`、`/z-report addTemplate ...` 时使用。
---

# z-report 报告生成

技能目录 = 本 SKILL.md 所在目录。除用户另有要求，配置、模板、报告都落在技能目录内；不往其它技能目录写。

## 何时使用

- 用户输入 `/z-report {key} ...`，或说「用 {key} 模板出一份 html / markdown 报告」：走「生成报告」。
- 用户输入 `/z-report addTemplate ...`，或要求新增 / 修改 / 覆盖一类报告模板：走「addTemplate」。
- 只是普通问答、不需要落盘成报告：不要用本技能，也不要在 reports/ 下留空文件。

## addTemplate

命令形态：`/z-report addTemplate {key} [-html] [-markdown] {模板需求描述}`

示例：`/z-report addTemplate ts代码审查报告 -html -markdown 审查用户指定范围的 ts 代码，按严重程度排序并标出代码位置`

执行步骤：

1. 解析出 key、格式标记、需求描述。格式标记至少一个，`-html` → html，`-markdown` → markdown。出现未知的 `-xxx` 标记：报错并列出支持项（markdown、html），不生成任何文件。key 只能是中文、字母、数字、`_`、`-`，不能含 `/`、`\`、`:`、`*`、`?`、`"`、`<`、`>`、`|` 或空白，否则直接报错，不生成任何文件。
2. 写文件前按本次要写的格式逐个判断是否覆盖：只查 `-html` 对应的 `templates/{key}.html`、`-markdown` 对应的 `templates/{key}.markdown`。要写的那份已存在才贴出既有内容问「是否覆盖」，得到明确答复再写，不要静默重写；本次没被点名的格式文件不动也不问（例如已有 html、本次只加 `-markdown`，不要再问要不要覆盖 html）。
3. 按需求设计章节骨架并写模板文件。模板用 `{{占位符}}` 标记待填内容，占位符名用中文、见名知意；章节标题、统计表、排序规则写进模板本身，保证同一个 key 每次出报告结构一致。同一次同时写 html 和 markdown 时，两份模板用同一套占位符名（内容占位符完全一致），章节顺序一一对应。
4. HTML 模板必须单文件：把 `templates/_base.css` 整段粘进 `<style>` 开头，再追加该模板专属样式；不引用 CDN、外部字体或图片；`<meta charset="utf-8">`，双击即可打开。`_base.css` 只是公共样式片段，不能当模板用。
5. 回写 `config/config.json`：已有同 key 则合并 supportFileType（去重，只保留 markdown / html），没有则新增 `{ "key": "{key}", "supportFileType": [...] }`。只改 config 数组，不重排其它字段；写回前 `JSON.parse` 自检。
6. 回复用户：章节清单、关键占位符表、可调整项（增删章节 / 改字段 / 改排序 / 改样式）、模板文件路径，等确认。
7. **不要顺手生成报告**，除非用户在同一句里也要求出报告。

## 生成报告

命令形态：`/z-report {key} [-html] [-markdown] {任务描述}`，也接受自然语言「用 {key} 模板出一份 html 报告，任务是 ...」。

1. 读配置：运行 `node {技能目录}/scripts/resolve-config.mjs resolve` 取合并后的 config 数组与 storageLocation；脚本跑不了（没有 Node）时按「配置与存储」的手工规则解析。
2. 校验 key：不存在则报错，并列出当前可用 key 及各自 supportFileType。
3. 校验格式：命令没写格式就用该 key 的 supportFileType 第一个；格式必须在该 key 的 supportFileType 内，否则拒绝并列出该 key 的支持项。supportFileType 只认 markdown / html，出现其它值要报错，不要静默忽略。
4. 载入模板 `templates/{key}.html` 或 `templates/{key}.markdown`；模板缺失则报错并提示先用 addTemplate 补。
5. **先干活再填模板**：按任务描述真实执行（读代码、跑命令、查数据），把结果按模板章节组织；没查到的写「未验证」并说明原因，不要编造结论或数字。
6. 填充全部 `{{占位符}}`，遵守「占位符约定」，保留模板章节顺序与样式骨架，不留残留占位符。
7. 时间戳：用 `date +%Y%m%d%H%M%S` 取本地 14 位，不要手写或臆测。文件名 = `{key}-{14位时间戳}.{html|md}`，例如 `ts代码审查报告-20261211131456.html`。模板扩展名是 .markdown，报告落盘用 .md。`{{报告时间}}` 统一写本地 `YYYY-MM-DD HH:MM:SS`（用 `date '+%Y-%m-%d %H:%M:%S'` 取），不要写成 14 位数字。
8. 存储位置：用 `pwd` 取当前工作区绝对路径（不要拿技能目录冒充工作区），运行 `node {技能目录}/scripts/resolve-config.mjs match-storage "$(pwd)"`，取输出 JSON 的 `targetDir`；未命中 storageLocation 时它返回技能目录下 `reports/`。脚本跑不了时按「配置与存储」的手工规则算。目标目录不存在就先创建。
9. 同名不覆盖：目标文件已存在则加 `-r2`（再冲突 `-r3`…）另存。
10. HTML 报告单文件、样式内联、无外部依赖；生成后把文件绝对路径和一句话摘要回给用户。

## 占位符约定

- 行占位符：位于 `<tbody>` 或 Markdown 表格数据行、名字以「行」结尾的占位符（如 `{{现状表格行}}`、`{{分类统计行}}`），按表头列数展开为 0..N 行；HTML 每行是完整 `<tr>…</tr>`，Markdown 每行是完整 `| … |`。
- 块占位符：可包含多段 HTML 或 Markdown 的占位符（如 `{{问题明细}}`、`{{风险清单}}`、`{{修复建议}}`），按模板已给的样式铺内容：`{{问题明细}}` 铺多张 `.issue` 卡片，`{{风险清单}}` 铺多个 `.risk` 卡片，`{{修复建议}}` 用带序号的 `<ol>` 或列表。
- 空集合：没有内容时写「无」——HTML 表格写一行 `<tr><td colspan="表头列数">无</td></tr>`，Markdown 表格写 `| 无 |` 并补空单元格到表头列数，块占位符写「无」；不要留空占位符或删掉整节。
- HTML 转义：填入的文本值里 `<`、`>`、`&` 转义成 `&lt;`、`&gt;`、`&amp;`；代码用 `<code>` / `<pre>` 包裹，不要为了排版插模板没约定的标签。
- 评级徽标：填充 `{{技术可行性结论}}`、`{{成本可行性结论}}`、`{{进度可行性结论}}`、`{{合规可行性结论}}` 时，按结论给同格 `<span class="pill">` 加类名：可行 → `ok`，有条件可行或部分可行 → `warn`，不可行 → `bad`。

## 配置与存储

- `config/config.json` 是总配置，也是唯一入口。include 声明字段有 `apiPath` 和 `storagePath` 两种（等价），值形如 `"./api.json"`（同级文件）或 `"./api/config.json"`（下级文件），可多层嵌套；本技能的 `storagePath: "./reports.json"` 就是这么把 storageLocation 拆到同级文件里的。
- include 路径按**声明它的那个文件所在目录**解析，不是按技能根目录；解析前按真实路径判重（同一次解析里同一文件只读一次），出现 A→B→A 这类循环引用直接报错退出，不要带病继续。
- 合并规则：先合并被 include 的文件，再合并声明它的文件；同层冲突时，声明方（更靠近根）的同名 key 优先。config 数组按 key 去重，supportFileType 取优先方。
- 以上解析用 `node {技能目录}/scripts/resolve-config.mjs resolve` 执行；没有 Node 跑不了脚本时，按这三条规则手工解析，并在汇报里注明用了手工兜底。
- `storageLocation` 结构是 `{"<工作区绝对路径>": "<相对工作区的目录>"}`，键必须是真实存在的绝对路径；「工作区目录」这类占位词不要照抄进配置。匹配用 `node {技能目录}/scripts/resolve-config.mjs match-storage "$(pwd)"`：键和工作区都先取真实路径，按路径边界匹配（`/a/b` 不命中 `/a/bc`），多个键命中取最长；没有 Node 时按同样规则手工匹配并注明。
- `reports/` 是没有命中 storageLocation 时的兜底目录，用 `.gitkeep` 保留空目录。
- 不改 zapi、fuioupay-pay-skill 等其它技能目录；部署到 `~/.dsh/skills`、`~/.skills-manager/skills` 属于单独动作，除非用户明确要求。

## 交付前自检

以下命令在技能目录执行，`<报告文件>` 换成实际落盘文件：

- [ ] 配置可解析、配置与模板一一对应：`node scripts/resolve-config.mjs check` 退出码 0（config 每个 key × 每个 supportFileType 都有 `templates/{key}.{html|markdown}`、supportFileType 只在 markdown / html 白名单内、同 key 两份模板占位符集合一致、storageLocation 键是存在的绝对路径、HTML 模板内联了 `_base.css`；任一不满足退出码非 0）。没有 Node 时用其它 JSON 工具核对 `config/config.json` 合法，并逐个 key × 格式比对模板文件是否存在。
- [ ] 报告文件名匹配 `^.+-[0-9]{14}\.(html|md)$`：`basename <报告文件> | grep -E '^.+-[0-9]{14}\.(html|md)$'` 退出码 0，时间戳与生成时 `date +%Y%m%d%H%M%S` 一致。
- [ ] 落盘路径与存储匹配一致：`node scripts/resolve-config.mjs match-storage "$(pwd)"` 输出的 `targetDir` 就是报告所在目录；未命中时确实落在 `reports/`。
- [ ] 模板占位符全部替换：`grep -n '{{' <报告文件>` 无输出（退出码 1 即通过）。
- [ ] HTML 没有外部资源：`grep -nE '<(link|script|img|iframe|video|audio|source)[^>]*(src|href)=|url\(|@import' <报告.html>` 无输出（退出码 1 即通过；正文 `<a href>` 不算，样式都在 `<style>` 内联）。
