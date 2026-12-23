#!/usr/bin/env bash
# Installs or updates memsplit for the current user. Run it inside Ubuntu (WSL); no sudo needed.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

BIN=$HOME/.local/bin
SHARE=$HOME/.local/share/memsplit
CONFIG=${XDG_CONFIG_HOME:-$HOME/.config}/memsplit/config
WINROOT=${MEMSPLIT_WINROOT:-/mnt/c}

die() { echo "install: $*" >&2; exit 1; }

command -v wslpath >/dev/null || die "this only works in Ubuntu on Windows (WSL)"
command -v python3 >/dev/null || die "python3 is missing. Install it with: sudo apt install python3"

# An existing config wins, so a WINHOME set by hand stays in use.
WINHOME=
# shellcheck source=/dev/null disable=SC2034
[[ ! -f $CONFIG ]] || WINHOME=$(declare -A PRESETS=(); source "$CONFIG" >/dev/null; echo "${WINHOME:-}")
if [[ -z $WINHOME ]]; then
    WINHOME=$(cd "$WINROOT" && Windows/System32/cmd.exe /d /c 'echo %USERPROFILE%' 2>/dev/null </dev/null | tr -d '\r') || WINHOME=
    [[ -z $WINHOME ]] || WINHOME=$(wslpath -u "$WINHOME")
fi
[[ -n $WINHOME && -d $WINHOME ]] || die "could not find your Windows user folder. Put WINHOME=/mnt/c/Users/<name> in $CONFIG and try again"

mkdir -p "$BIN" "$SHARE" "$(dirname "$CONFIG")" "$WINHOME/AppData/Local/memsplit"
cp firmware.ps1 "$WINHOME/AppData/Local/memsplit/firmware.ps1"
install -m 644 tui.py "$SHARE/tui.py"
# install puts a new file in place, so a memsplit that is running this update keeps reading its old one.
install -m 755 memsplit "$BIN/memsplit"

if [[ ! -f $CONFIG ]]; then
    {
        printf 'WINHOME=%q\n' "$WINHOME"
        cat <<'EOF'

# Settings for memsplit, read as bash. Updates leave this file alone.
# Remove the # in front of a line to change it. These are the defaults.

# Presets: GPU GB and Ubuntu GB. Windows gets the rest. ORDER is what is shown.
# PRESETS[balanced]="64 28"
# PRESETS[mine]="72 26"
# ORDER=(gpu balanced ubuntu nobasalt)

# USABLE=126         # GB to divide on a 128 GB machine
# MIN_WINDOWS=10     # refuse to leave Windows less than this
# BASALT_CONFIG=$HOME/apps/basalt-config.json
# MODEL_ROOM=12      # GB of GPU memory on top of a model's weights
# MODEL_WINDOWS=34   # GB for Windows when you choose a model
EOF
    } >"$CONFIG"
fi

echo "Installed $("$BIN/memsplit" version). Settings: $CONFIG"
grep -qE '^memory=[0-9]+GB[[:space:]]*$' "$WINHOME/.wslconfig" 2>/dev/null ||
    echo "Note: add a line like memory=28GB under [wsl2] in $WINHOME/.wslconfig before you switch."
command -v uv >/dev/null || echo "Note: 'memsplit ui' needs uv: https://docs.astral.sh/uv/getting-started/installation/"
[[ :$PATH: == *":$BIN:"* ]] || echo "Note: $BIN is not on your PATH. Open a new terminal, or add it."
