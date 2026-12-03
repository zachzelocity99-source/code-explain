# code-explain · 剪贴板 Python 代码讲解悬浮窗

复制一段 Python 代码（⌘C），屏幕角落的悬浮窗就会用中文逐块讲清楚：每个部件起什么作用、背后的原理是什么。讲解里的术语可以点开看定义，看懂的概念可以收藏进记忆本，再让 AI 整理成复习总结和自测题。

这是一个 macOS 原生小程序（Swift + WKWebView），也是一个 [Claude Code](https://claude.com/claude-code) skill：在 Claude Code 里说“开代码讲解助手”就能启动。

<p>
<img src="docs/term-card.png" width="420" alt="点击术语弹出定义卡片">
<img src="docs/notebook.png" width="300" alt="记忆本：收藏的概念与 AI 总结">
</p>

## 功能

### 复制即讲解
- **自动识别 Python**：程序在后台读剪贴板，用本地规则给新内容打分，只有像 Python 代码的才会发去讲解。复制普通文字、网址、中文段落都会被忽略。
- **四段式中文讲解**：一句话总览 → 逐块讲解（先贴原代码，再解释部件的作用和原理）→ 运行顺序（带一个小例子）→ 容易踩的坑。
- **流式显示**：讲解边生成边显示，代码带语法高亮。
- **简要 / 详细**两档，字号可调，窗口置顶、可拖动、可缩放，位置会被记住。

### 多种模型，按 key 自动切换接口
key 放在 `keys.txt` 里，程序根据 key 的前缀自己判断该调哪家的接口：

| key 的样子 | 走哪个接口 | 默认模型 |
|---|---|---|
| `sk-ant-…` | Anthropic Messages API | `claude-sonnet-5-5` |
| 其他 `sk-…` | DeepSeek | `deepseek-flash` |
| 任意 key，另写一行 `base_url=…` | 该地址的 OpenAI 兼容接口（Kimi、通义、OpenAI 等） | 用 `model=…` 指定 |

也可以不填 key，直接用本机的 `claude` 命令行（Claude Code），用的是你自己的 Claude 订阅额度。顶栏按钮可以在“API / Claude CLI”之间一键切换。

### 术语知识库
- 内置 **168 条**写给零基础学习者的中文词条，覆盖关键字、内置函数、常用方法、标准库与常见第三方库、常见异常，以及推导式、可哈希、解包、作用域、浅拷贝等概念。
- 讲解里的**行内代码**、**代码块中的关键字和函数名**、**正文里的中文术语**都可以点击，点击后弹出卡片，显示定义、最小例子和相关术语，相关术语也能接着点。
- 知识库里没有的术语，点「让 AI 解释并收录」，AI 会写一条词条存进本地，知识库越用越全。

### 收藏与记忆本
- 术语卡片上点 ☆ 收藏，程序会记下收藏日期，以及它在当时那段代码里出现的那一行。收藏过的术语在讲解里显示为金色下划线。
- 「★本」打开记忆本，收藏的概念按类别分组列出。
- **AI 总结**：生成概念地图、易混对比、一句话记忆和 5 道自测题。答案集中放在最后，方便先自己做再对答案。
- **导出**为独立的 HTML，在浏览器里按 ⌘P 就能存成 PDF。

## 费用：监听本身不花 token

监听剪贴板和判断是不是代码都在本机完成，不联网。只有下面几种情况会调用模型：

- 复制了一段**新的** Python 代码。复制同一段不会重复讲，讲过的会读缓存。
- 点 ↻ 强制重讲。
- 点「让 AI 解释并收录」。
- 在记忆本里点「AI 总结」。

自己写代码、频繁复制粘贴的时候，可以点 ⏸ 暂停监听。

## 安装

**环境要求**：macOS 12 及以上；Xcode Command Line Tools，用于提供 `swiftc`，可以运行 `xcode-select --install` 安装。读剪贴板**不需要任何系统权限**。

```bash
git clone https://github.com/zachzelocity99-source/code-explain.git ~/.claude/skills/code-explain
bash ~/.claude/skills/code-explain/build.sh
```

> 必须克隆到 `~/.claude/skills/code-explain`：程序按这个路径找 key 文件、术语库和记忆本。这个位置同时也是 Claude Code 的 skill 目录。

## 配置 key（可选）

第一次编译时，会从 `keys.example.txt` 复制出一份 `keys.txt`，文件权限是 600。打开它，把“在这里粘贴你的key”那一行换成你的 key，保存即可，不用重启：

```bash
open -e ~/.claude/skills/code-explain/keys.txt
```

- 只用第一个 key。想换的话，把要用的那个挪到最前面，或者把其他的用 `#` 注释掉。
- 想确认现在会走哪个接口：运行 `~/.claude/skills/code-explain/bin/code-explain --which-api`，key 只显示前 6 位。
- `keys.txt` 已被 `.gitignore` 忽略，不会被提交。
- 文件里没有 key 时，程序会退回去读环境变量 `DEEPSEEK_API_KEY` / `ANTHROPIC_API_KEY`。

## 使用

```bash
bash ~/.claude/skills/code-explain/start.sh                 # 启动（会先关掉旧进程）
bash ~/.claude/skills/code-explain/start.sh --level brief   # 简要模式
bash ~/.claude/skills/code-explain/start.sh --engine cli --claude-model opus
```

| 参数 | 说明 |
|---|---|
| `--engine api\|cli` | `api` 用 keys.txt 里的 key；`cli` 用本机 `claude` 命令 |
| `--claude-model 名` | cli 引擎的模型，默认 `sonnet` |
| `--level brief\|detail` | 简要 / 详细 |
| `--prompt "文本"` | 追加讲解要求，如 `--prompt "类相关的多讲一点"` |

顶栏按钮从左到右依次是：状态、引擎切换、简/详、A− A+、↻ 强制重讲、★本、⏸ 暂停、✕ 退出。

在 Claude Code 里，直接说“开代码讲解助手”“换成 Claude 讲解”“关掉代码讲解”即可。

## 文件结构

```
code-explain/
├── SKILL.md              Claude Code skill 说明（触发词与行为细节）
├── src/CodeExplain.swift 全部源码：剪贴板监听、模型调用、悬浮窗与页面
├── build.sh              编译并打包 CodeExplain.app
├── start.sh              启动脚本
├── keys.example.txt      key 文件模板
├── glossary/
│   ├── build_base.py     基础术语库的源数据，改完运行它重新生成
│   └── base.json         基础术语库（168 条）
└── notebook/             收藏、AI 总结、导出文件（本地生成，不进仓库）
```

## 自定义

- **讲解风格**：改 `src/CodeExplain.swift` 里的 `buildPrompt()`，然后重新运行 `build.sh`。
- **什么算 Python**：改 `pythonScore()`，门槛是 3 分。调试打分可以用 `printf '代码' | bin/code-explain --test-detect`。
- **补充或修改词条**：编辑 `glossary/build_base.py`，运行 `python3 glossary/build_base.py`，然后重启程序。
- **记忆本总结的格式**：改 `summaryPrompt()`。

## 隐私

- 代码只会发给你选的那家模型服务，不经过其他任何服务器。
- key、收藏、总结和 AI 收录的词条都只存在本机，并且都在 `.gitignore` 里。
- 程序不保存剪贴板历史；讲解缓存只在内存里，退出就清空。

## License

MIT
