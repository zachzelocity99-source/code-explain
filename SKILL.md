---
name: code-explain
description: 剪贴板 Python 代码讲解悬浮窗——常驻监听剪贴板，一旦复制（⌘C）到 Python 代码，就在可拖动的置顶小窗里用中文逐块讲解每个部件的作用和原理（总览 → 逐块讲解 → 运行顺序 → 易踩的坑），流式显示、带语法高亮。讲解模型可选：keys.txt 里放的 API key（按 key 前缀自动选 DeepSeek / Anthropic / 自定义 OpenAI 兼容地址），或本机 claude CLI，窗口内一键切换。用户说"开代码讲解助手""帮我讲剪贴板里的代码""复制代码自动解释""Python 代码悬浮窗讲解""code explain""关掉代码讲解""换成 DeepSeek/Claude 讲解""换个 key""key 放哪""讲得简单点/详细点"时使用。
---

# 剪贴板代码讲解助手

macOS 悬浮小程序。每 0.4 秒检查一次剪贴板，发现变化就打分判断是不是 Python 代码。分数够了就把代码发给模型，讲解以流式方式显示在置顶的毛玻璃小窗里。
**读剪贴板不需要任何系统权限**，没有授权弹窗。

## 目录

```
~/.claude/skills/code-explain/
  glossary/base.json  ← 基础术语库（168 条），由 glossary/build_base.py 生成
  glossary/user.json  ← 点「让 AI 解释并收录」新增的词条，可手改，同名覆盖基础库
  notebook/favorites.json ← 收藏的术语（日期 + 遇到它的那行代码）
  notebook/summary.md ← 最近一次 AI 总结；notebook/记忆本.html ← 导出文件
  keys.example.txt    ← key 文件模板（keys.txt 由它生成，keys.txt 不进仓库）
  keys.txt            ← 放 API key（权限 600），每次讲解前重读，改了不用重启
  start.sh            ← 启动脚本（先关旧进程；也能继承 shell 环境变量）
  CodeExplain.app     ← 程序本体，open 它也能启动
  bin/code-explain    ← 同一程序的 CLI 形态（调试用）
  src/CodeExplain.swift
  build.sh            ← 改源码后重新编译
```

`CodeExplain.app` 不存在时，先跑 `bash ~/.claude/skills/code-explain/build.sh`。

## 启动与关闭

```bash
bash ~/.claude/skills/code-explain/start.sh                     # 默认：有 DeepSeek 密钥用 DeepSeek，否则 Claude
bash ~/.claude/skills/code-explain/start.sh --engine claude --claude-model opus
```

| 参数 | 说明 |
| --- | --- |
| `--engine api\|cli` | `api` 用 keys.txt 里的 key；`cli` 用本机 claude 命令。窗口里点按钮切换后会记住 |
| `--claude-model 名` | 仅 cli 引擎有效，默认 `sonnet`，也可 `opus`、`haiku` |
| `--level brief\|detail` | 简要 / 详细，窗口里「简/详」按钮也能切 |
| `--prompt "文本"` | 追加要求，如 `--prompt "我刚学到函数，类相关的多讲一点"` |

关闭：点小窗的 `✕`，或 `pkill -f CodeExplain.app/Contents/MacOS/code-explain`。
`start.sh` 会先关掉旧进程再启动，所以改参数时直接重跑即可。

### API key：keys.txt

key 放在 `~/.claude/skills/code-explain/keys.txt` 里。它由 `keys.example.txt` 在第一次编译或启动时复制生成，并且已被 `.gitignore` 忽略，不会被提交到仓库。
- `#` 开头的行是注释。第一行像 key 的内容就是要用的 key，也可以写成 `DEEPSEEK_API_KEY=sk-…`。
- **接口由 key 自动决定**：`sk-ant-` 开头走 Anthropic Messages API，默认模型 `claude-sonnet-5-5`；其他 `sk-` 开头走 DeepSeek，默认模型 `deepseek-flash`。
- 可选两行：`model=…` 指定模型；`base_url=…` 指定地址，指定后按 OpenAI 兼容格式发到该地址，可接 Kimi、通义、OpenAI 等。
- 程序每次讲解前都重新读这个文件，换 key 后点 ↻ 就会生效。缓存按“接口 + 模型”区分，换了 key 不会读到旧的讲解。
- 文件里没有 key 时，依次退回到环境变量 `DEEPSEEK_API_KEY`、`ANTHROPIC_API_KEY`，再退回到 launchctl。
- 检查会走哪个接口：`~/.claude/skills/code-explain/bin/code-explain --which-api`（key 只显示前 6 位）。
- **不要在对话里回显 key，不要把 keys.txt 的内容贴出来。**

### Claude 引擎

调用本机 `claude -p`，不需要另外的 API 密钥，用的是用户自己的 Claude 订阅。
带 `--setting-sources project` 是有意为之：不加载用户级设置，免得全局的输出风格（如 learning 模式的 ★ Insight）混进讲解。

## 界面

顶栏从左到右：状态文字、引擎按钮（显示 key 识别出的接口名，如 DeepSeek / Anthropic；或 Claude CLI）、`简/详`、`A− A+` 字号、`↻`、`⏸`、`✕`。拖动顶栏或窗口空白处可以移动窗口，右下角可以改大小，位置会被记住。

- `↻`：把当前剪贴板内容**强制**重讲一遍。不看缓存，也不判断是不是代码。代码被误判为"不像 Python"时用它。切换引擎或详细度后，也用它重讲。
- `⏸`：暂停监听，同时中止正在进行的讲解。
- 状态栏常见信息：`讲解中…`、`已讲解 · 模型 · N 秒`、`已讲解（缓存）`、`剪贴板不像 Python 代码 · 忽略`、`出错 · 点 ↻ 重试`。

## 术语知识库

讲解里的术语可以点击，点击后在悬浮窗里弹出一张小卡片，内容是：术语、中文名、类别、定义、最小例子、相关术语。相关术语也能点，点了直接切换卡片。按 Esc、点卡片外面或滚动讲解，都会关掉卡片。

**哪些地方可点**
- 行内代码：如 `Counter`、`text.split()`。先查整串，查不到就去掉括号和对象前缀再查，所以 `text.split()` 会命中 `split`。
- 代码块里的关键字和函数名，有虚线下划线。
- 正文里的中文术语：如“列表推导式”“可哈希”。每个术语只标第一次出现，避免满屏都是下划线。纯英文单词在正文里不识别，太容易误伤。

**收录新术语**：知识库里没有的行内代码也能点，卡片上会出现「让 AI 解释并收录」按钮。点了之后用当前引擎写一条词条，写进 `glossary/user.json`，以后就能直接查到。用 Claude CLI 引擎时，收录固定调用 haiku，图快。

**改基础库**：编辑 `glossary/build_base.py`，然后运行 `python3 glossary/build_base.py`，重启程序生效。词条格式是 `k / zh / cat / d / ex / aka（别名）/ see（相关）`。

**调试**：`bin/code-explain --engine api --define 术语` 会打印 AI 写的词条，但不写入 user.json。

## 收藏与记忆本

- **收藏**：术语卡片右上角的 ☆，点一下变成 ★，再点一下取消收藏。收藏时会记下日期；如果是代码里的术语，还会记下它在当前代码里出现的那一行。收藏过的术语在讲解里显示为金色下划线。
- **记忆本**：点顶栏的「★本」打开，收藏的概念按类别分组成卡片。卡片里的 ★ 用来取消收藏，「相关」里的术语可以点开查看。点「返回讲解」回到上一次的讲解。复制新代码时，也会自动切回讲解页面。
- **AI 总结**：用当前引擎按 `summaryPrompt()` 生成，分四节：概念地图、易混对比、一句话记忆、自测题。自测题的答案集中放在最后一节，方便先自己做再看答案。总结以流式显示，完成后保存到 `notebook/summary.md`，下次打开记忆本时直接显示。每次总结会花一次 token。
- **导出**：生成 `notebook/记忆本.html`，自动用浏览器打开，按 ⌘P 可以存成 PDF。导出内容包括 AI 总结和全部卡片。

## 行为逻辑（排查问题时对照）

1. **判断是不是 Python**：用 `pythonScore()` 打分，≥3 分才讲。
   - 加分：强特征每项 +2，包括 `def/class` 行、`import`、以冒号结尾的控制语句、装饰器、`__main__`、`return`、`print(`、`self.`、`>>>`、推导式；“缩进块 + 冒号行”同时出现也 +2。弱特征每项 +1，包括赋值、f-string、`None/True/False`、`#` 注释、函数调用行。
   - 减分：JS/C 类关键字 −3；以中文为主、几乎没有代码符号的散文 −4。
   - 门槛偏保守，因为复制一段普通文字不应该触发一次付费调用。过于简单的单行（如 `x = 1`）会被忽略，需要讲就点 ↻。
   - 调试打分：`printf '代码' | ~/.claude/skills/code-explain/bin/code-explain --test-detect`。
2. **不重复讲**：再次复制同一段代码时不会再触发；不同代码会按"代码 + 引擎 + 详细度"缓存，换回来时直接显示缓存。
3. **不自己触发自己**：在讲解窗口里选中文字复制，不会触发讲解。
4. **新代码打断旧讲解**：上一段还在讲时复制了新代码，旧请求会被中止，改讲新的。
5. 超过 15000 字符的内容不会自动讲。

## 提示词要点

提示词在 `buildPrompt()` 里，目标是"零基础学生能看懂的中文讲解"。输出分四节：一句话总览、逐块讲解（先贴原代码，再说部件作用与原理）、运行顺序（附一个小例子）、容易踩的坑。
窗口很窄，所以要求模型不用表格。看不到定义的函数，要求模型明说"推测"，不许编造。
想调整讲解风格时改这里，改完要跑 `build.sh`。

## 已知情况

- deepseek-flash 会先思考约 20 秒，这段时间状态栏显示“思考中…”，之后才开始输出正文。
- 已测试：剪贴板检测、悬浮窗、Claude CLI 与 DeepSeek 流式讲解、key 前缀路由、术语卡片、记忆本。用真实 key 调用 Anthropic API 的路径尚未测试。
