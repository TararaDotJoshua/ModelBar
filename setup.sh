#!/bin/zsh
# Creates (or updates) the Python environment ModelBar uses to download and serve MLX models.
#   ./setup.sh            create the venv if needed, install anything missing
#   ./setup.sh --upgrade  also upgrade packages within the ranges in requirements.txt
set -euo pipefail
cd "$(dirname "$0")"

UPGRADE=()
[[ "${1:-}" == "--upgrade" ]] && UPGRADE=(--upgrade)

DIR="$HOME/Library/Application Support/ModelBar"
VENV="$DIR/venv"
mkdir -p "$DIR"

# MLX needs Python 3.11–3.13. Newer system Pythons don't have wheels yet.
find_python() {
  local v p
  for v in 3.12 3.11 3.13; do
    for p in "$(command -v python$v 2>/dev/null || true)" \
             "/opt/homebrew/opt/python@$v/bin/python$v" \
             "/opt/homebrew/bin/python$v"; do
      [[ -n "$p" && -x "$p" ]] && { echo "$p"; return 0; }
    done
  done
  return 1
}

ok_version() { "$1" -c 'import sys; sys.exit(0 if (3,11) <= sys.version_info[:2] <= (3,13) else 1)' 2>/dev/null; }

if [[ -x "$VENV/bin/python" ]] && ok_version "$VENV/bin/python"; then
  echo "==> Using existing venv ($("$VENV/bin/python" -V))"
else
  if ! PY=$(find_python); then
    if command -v brew >/dev/null; then
      echo "==> No Python 3.11–3.13 found. Installing python@3.12 with Homebrew"
      brew install python@3.12
      PY=$(find_python)
    else
      echo "error: Python 3.11–3.13 is required and Homebrew isn't installed." >&2
      echo "       Install Homebrew (https://brew.sh) and run: brew install python@3.12" >&2
      exit 1
    fi
  fi
  echo "==> Creating venv with $PY ($("$PY" -V))"
  rm -rf "$VENV"
  "$PY" -m venv "$VENV"
fi

echo "==> Installing Python packages (mlx-lm, huggingface_hub, hf-xet)"
"$VENV/bin/pip" install -q --upgrade pip
"$VENV/bin/pip" install -q "${UPGRADE[@]}" -r requirements.txt
"$VENV/bin/python" -c 'import mlx_lm, huggingface_hub; print("    mlx-lm", mlx_lm.__version__, "· huggingface_hub", huggingface_hub.__version__)'
[[ -x "$VENV/bin/mlx_lm.server" ]] || { echo "error: mlx_lm.server missing from the venv" >&2; exit 1; }
echo "MLX runtime ready in $VENV"
