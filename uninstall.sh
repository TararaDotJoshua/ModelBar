#!/bin/zsh
# Removes ModelBar, its Python runtime, settings and logs.
# Downloaded models (~/.cache/huggingface) and your OpenCode config are left alone.
#   ./uninstall.sh       ask first
#   ./uninstall.sh -y    don't ask
set -euo pipefail

APP="${MODELBAR_APP_DIR:-/Applications}/ModelBar.app"
SUPPORT="$HOME/Library/Application Support/ModelBar"
LOGS="$HOME/Library/Logs/ModelBar"

echo "This removes:"
for p in "$APP" "$SUPPORT" "$LOGS"; do [[ -e "$p" ]] && echo "  $p"; done
if [[ "${1:-}" != "-y" ]]; then
  read -q "REPLY?Continue? [y/N] " || { echo; echo "Cancelled."; exit 0; }
  echo
fi

pkill -x ModelBar 2>/dev/null || true
pkill -f "ModelBar/venv/bin/mlx_lm.server" 2>/dev/null || true
sleep 1
rm -rf "$APP" "$SUPPORT" "$LOGS"

echo "ModelBar removed."
echo "Still on disk, in case you want them:"
echo "  ~/.cache/huggingface/hub        downloaded models (delete to reclaim space)"
echo "  ~/.config/opencode/opencode.json  the \"mlx\" provider entry ModelBar added"
