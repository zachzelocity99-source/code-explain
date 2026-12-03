#!/bin/bash
# 从登录 shell 启动，继承 ~/.zshrc 等处 export 的 DEEPSEEK_API_KEY（直接 open .app 拿不到 shell 环境变量）
DIR="$HOME/.claude/skills/code-explain"
# 第一次启动：从模板生成 keys.txt（keys.txt 已被 .gitignore 忽略，不会被提交）
[ -f "$DIR/keys.txt" ] || { cp "$DIR/keys.example.txt" "$DIR/keys.txt"; chmod 600 "$DIR/keys.txt"; }
mkdir -p "$DIR/notebook"
BIN="$HOME/.claude/skills/code-explain/CodeExplain.app/Contents/MacOS/code-explain"
pkill -f "CodeExplain.app/Contents/MacOS/code-explain" 2>/dev/null
ARGS=""; for a in "$@"; do ARGS+=" $(printf '%q' "$a")"; done
"${SHELL:-/bin/zsh}" -lic "nohup '$BIN'$ARGS >/dev/null 2>&1 &" >/dev/null 2>&1
sleep 0.5; pgrep -f "CodeExplain.app/Contents/MacOS/code-explain" >/dev/null && echo "代码讲解助手已启动" || echo "启动失败"
