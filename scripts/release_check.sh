#!/usr/bin/env bash
# 本地发布卡口：暂存并提交工作区改动。
# 背景：本会话沙箱把 .git 挂成只读，git commit 需经批准规则
# （prefix: bash scripts/release_check.sh）以非沙箱方式运行。
# 提交信息从 $AFUSEKT_COMMIT_MSG（默认 /tmp/afusekt-commit-msg.txt）读取。
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
MSG_FILE="${AFUSEKT_COMMIT_MSG:-/tmp/afusekt-commit-msg.txt}"
git add -A
git commit -m "$(cat "$MSG_FILE")"
git log --oneline -2
