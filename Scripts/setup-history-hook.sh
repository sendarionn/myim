#!/bin/sh
set -eu
root=$(git rev-parse --show-toplevel)
cd "$root"
command -v python3 >/dev/null || { echo '履歴検証には Python 3 が必要です' >&2; exit 1; }
[ -x .githooks/pre-commit ] || { echo '管理下の pre-commit が実行できません' >&2; exit 1; }

if configured=$(git config --get core.hooksPath); then
    if [ "$configured" != .githooks ]; then
        printf '既存の core.hooksPath (%s) を維持しました。既存の pre-commit から Scripts/verify-history.sh を呼び出してください\n' "$configured" >&2
        exit 1
    fi
else
    hooks=$(git rev-parse --git-path hooks)
    for hook in "$hooks"/*; do
        [ -f "$hook" ] && [ -x "$hook" ] || continue
        case "$hook" in *.sample) continue ;; esac
        printf '既存のhook (%s) を維持しました。既存のhook構成に Scripts/verify-history.sh を組み込んでください\n' "$hook" >&2
        exit 1
    done
    git config --local core.hooksPath .githooks
fi
echo '履歴検証hookを有効化しました (core.hooksPath=.githooks)'
