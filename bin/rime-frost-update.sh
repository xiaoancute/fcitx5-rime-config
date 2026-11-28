#!/usr/bin/env bash
# 白霜拼音（gaboolic/rime-frost）词库自动更新
# 只做：git pull --ff-only -> rime_deployer --build -> fcitx5-remote -r
# 不修改任何 .custom.yaml / schema / 本地配置
set -uo pipefail

RIME="${RIME_DIR:-$HOME/.local/share/fcitx5/rime}"
SHARED="/usr/share/rime-data"
LOG="$HOME/.local/state/rime-frost-update.log"

mkdir -p "$(dirname "$LOG")"
if [ -f "$LOG" ] && [ "$(stat -c%s "$LOG" 2>/dev/null || echo 0)" -gt 1048576 ]; then
  tail -n 500 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi
exec >>"$LOG" 2>&1

echo "=== $(date '+%F %T') start ==="
cd "$RIME" || { echo "no rime dir: $RIME"; exit 1; }
before=$(git rev-parse HEAD 2>/dev/null) || { echo "not a git repo"; exit 1; }

if ! git pull --ff-only --quiet; then
  echo "pull failed: 本地改动与上游冲突或网络不可用"
  command -v notify-send >/dev/null && notify-send -a "Rime 词库" "自动更新失败" "本地改动与上游冲突，详见 $LOG"
  exit 1
fi

after=$(git rev-parse HEAD)
if [ "$before" = "$after" ]; then
  echo "up to date: $after"
  exit 0
fi
echo "updated: $before -> $after"

if ! rime_deployer --build "$RIME" "$SHARED"; then
  echo "deploy failed"
  command -v notify-send >/dev/null && notify-send -a "Rime 词库" "词库已更新但部署失败" "详见 $LOG"
  exit 1
fi
echo "deployed ok"

if pgrep -x fcitx5 >/dev/null 2>&1; then
  fcitx5-remote -r || true
  echo "fcitx5 reloaded"
fi
echo "=== $(date '+%F %T') done ==="
