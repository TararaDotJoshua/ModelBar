#!/bin/zsh
# ModelBar installer. Checks dependencies, sets up the MLX Python runtime,
# builds the app and installs it to /Applications.
#
#   ./install.sh              from a checkout
#   ./install.sh --upgrade    also upgrade the Python packages
#   curl -fsSL https://raw.githubusercontent.com/TararaDotJoshua/ModelBar/main/install.sh | zsh
set -euo pipefail

REPO_URL="https://github.com/TararaDotJoshua/ModelBar.git"
SUPPORT="$HOME/Library/Application Support/ModelBar"

say()  { print -P "%F{cyan}==>%f $*"; }
warn() { print -P "%F{yellow}warning:%f $*" >&2; }
die()  { print -P "%F{red}error:%f $*" >&2; exit 1; }

# ---- 1. System checks -------------------------------------------------------
[[ "$(uname -s)" == "Darwin" ]] || die "ModelBar only runs on macOS."
[[ "$(uname -m)" == "arm64" ]]  || die "ModelBar needs an Apple Silicon Mac (MLX doesn't run on Intel)."
OSV=$(sw_vers -productVersion)
(( ${OSV%%.*} >= 14 )) || die "macOS 14 or later is required (this Mac has $OSV)."

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null; then
  warn "The Xcode Command Line Tools (Swift compiler) aren't installed."
  xcode-select --install 2>/dev/null || true
  die "Finish the Command Line Tools install in the dialog that just opened, then run this installer again."
fi
say "macOS $OSV · $(swiftc --version 2>&1 | head -1 | sed 's/ (.*//')"

MEM_GB=$(( $(sysctl -n hw.memsize) / 1073741824 ))
(( MEM_GB >= 16 )) || warn "This Mac has ${MEM_GB} GB of RAM. Only the smallest models will fit."

# ---- 2. Locate (or fetch) the source ----------------------------------------
SRC="${0:A:h}"
if [[ ! -f "$SRC/Sources/App.swift" ]]; then
  # Piped from curl: no checkout next to us, so clone one.
  command -v git >/dev/null || die "git is required (it ships with the Command Line Tools)."
  SRC="$SUPPORT/src"
  mkdir -p "$SUPPORT"
  if [[ -d "$SRC/.git" ]]; then
    say "Updating source in $SRC"
    git -C "$SRC" pull -q --ff-only
  else
    say "Downloading ModelBar to $SRC"
    rm -rf "$SRC"
    git clone -q --depth 1 "$REPO_URL" "$SRC"
  fi
fi
cd "$SRC"

# ---- 3. Python runtime (venv + mlx-lm) --------------------------------------
./setup.sh "$@"

# ---- 4. Build and install the app -------------------------------------------
say "Building ModelBar.app"
./build.sh

# ---- 5. Optional: OpenCode --------------------------------------------------
if command -v opencode >/dev/null; then
  say "OpenCode found: $(opencode --version 2>/dev/null | head -1)"
else
  warn "OpenCode isn't installed. ModelBar works without it, but to use your models"
  warn "from the OpenCode CLI, install it:  brew install opencode   (https://opencode.ai)"
fi

print
say "Done. Look for the ModelBar icon in your menu bar."
print "    Pick a model, hit download, then start it. Models are several GB each."
