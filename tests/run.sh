#!/usr/bin/env bash
# Runs memsplit, the installer and updates against stand-ins. Touches nothing outside a temporary folder.
# The stand-ins are written with printf '%s', so single quotes around $ are intended.
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

export HOME=$T/home T MEMSPLIT_WINROOT=$T/c MEMSPLIT_NVIDIA_SMI=$T/bin/nvidia-smi PATH=$T/bin:$PATH
unset XDG_CONFIG_HOME
USERDIR=$T/c/Users/Test FW=$T/c/Users/Test/AppData/Local/memsplit CONFIG=$HOME/.config/memsplit/config
SYS=$T/c/Windows/System32
mkdir -p "$HOME/apps" "$T/bin" "$T/release" "$USERDIR" "$SYS/WindowsPowerShell/v1.0"

standin() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$1"; chmod +x "$1"; }
standin "$SYS/cmd.exe" 'printf "C:\\\\Users\\\\Test\r\n"'
standin "$SYS/shutdown.exe" 'echo "shutdown $*" >>"$T/log"'
standin "$SYS/WindowsPowerShell/v1.0/powershell.exe" '
    [[ ! -f $T/decline ]] || exit 5
    [[ "$*" =~ -Action\ ([a-z]+)\ -SizeMiB\ ([0-9]+) ]]
    echo "firmware ${BASH_REMATCH[1]} ${BASH_REMATCH[2]}" >>"$T/log"
    echo "{\"storedMiB\":65536,\"explicit\":true,\"appliedMiB\":65536,\"statusCode\":1,\"minMiB\":4096,\"maxMiB\":98304,\"defaultMiB\":64000,\"stepMiB\":512}" \
        >"$T/c/Users/Test/AppData/Local/memsplit/result.json"'
standin "$T/bin/wslpath" 'if [[ $1 == -u ]]; then echo "$T/c/Users/Test"; else echo "$2"; fi'
standin "$T/bin/nvidia-smi" 'if [[ $1 == *used* ]]; then echo "65536, 2048"; else echo 65536; fi'
standin "$T/bin/free" 'echo "Mem: 27900 9000 0 0 0 18000"'
standin "$T/bin/sudo" '[[ $1 == -* ]] || "$@"'
standin "$T/bin/systemctl" 'case $1 in is-*) [[ -f $T/basalt ]] ;; *) echo "systemctl $*" >>"$T/log" ;; esac'
standin "$T/bin/journalctl" 'printf "%s\n" "[server] loading big (x)" "[server] placed   cuda0 50.5GiB"'
# A release server: gh when "logged in", curl otherwise.
standin "$T/bin/gh" '
    [[ -f $T/login ]] || exit 1
    case "$1 $2" in
        "auth token") echo token ;;
        "release view") cat "$T/release/tag" ;;
        "release download") while [[ $1 != --dir ]]; do shift; done; cp "$T"/release/memsplit.tar.gz* "$2" ;;
    esac'
standin "$T/bin/curl" '
    [[ -f $T/release/tag ]] || exit 22
    out=; url=${*: -1}
    while (($#)); do [[ $1 != -o ]] || out=$2; shift; done
    if [[ $url == https://api.github.com/* ]]; then echo "{\"tag_name\": \"$(cat "$T/release/tag")\"}"
    else cp "$T/release/$(basename "$url")" "$out"; fi'
printf '[wsl2]\nmemory=28GB\nswap=8GB\n' >"$USERDIR/.wslconfig"
printf '{"models": [{"alias": "big", "model": "/none/big-7-nano.basalt"},], // comment\n}' >"$HOME/apps/basalt-config.json"

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { [[ $OUT == *"$1"* ]] || fail "expected '$1' in: $OUT"; }
ok() { OUT=$("$@" 2>&1 </dev/null) || fail "$* failed: $OUT"; }
bad() { ! OUT=$("$@" 2>&1 </dev/null) || fail "$* should have failed: $OUT"; }
log() { [[ $(cat "$T/log" 2>/dev/null) == "$1" ]] || fail "expected log '$1', got: $(cat "$T/log" 2>/dev/null)"; rm -f "$T/log"; }
M=$HOME/.local/bin/memsplit

# install
VERSION=$(sed -nE 's/^VERSION=(.*)/\1/p' memsplit)
ok ./install.sh; has "Installed memsplit $VERSION"
[[ -f $FW/firmware.ps1 && -f $HOME/.local/share/memsplit/tui.py ]] || fail "files are missing"
grep -qx "WINHOME=$USERDIR" "$CONFIG" || fail "WINHOME is not in the config"

# status, config and models
ok "$M"; has "balanced        64      28"; has "big             64      28"
echo 'PRESETS[mine]="72 26"; ORDER+=(mine)' >>"$CONFIG"
ok "$M" mine --dry-run; has "GPU 72 GB, Ubuntu 26 GB, Windows about 28 GB"
ok "$M" big7nano --dry-run; has "already your split"
ok "$M" json; has "\"version\": \"$VERSION\""; has '"name": "mine"'
bad "$M" 100 20; bad "$M" 90 30; bad "$M" nothing; bad "$M" --wrong
log ""

# switching
ok "$M" ubuntu --no-reboot; log "firmware set 49152"
grep -qx memory=44GB "$USERDIR/.wslconfig" || fail ".wslconfig was not updated"
grep -qx swap=8GB "$USERDIR/.wslconfig" || fail ".wslconfig lost a line"
ok "$M"; has "Waiting for a restart: GPU 48 GB"
touch "$T/decline"; bad "$M" gpu --no-reboot; has "was not changed"; rm "$T/decline"
grep -qx memory=44GB "$USERDIR/.wslconfig" || fail "a declined prompt changed .wslconfig"
touch "$T/basalt"
ok "$M" nobasalt --reboot
log $'firmware set 8192\nsystemctl disable --now --quiet basalt\nshutdown /r /t 30'
ok "$M" check; has "GPU size this boot: 64 GB (applied)"; log "firmware get 0"

# updates, with and without a GitHub login
release() { # release VERSION: builds the current files as that version
    rm -rf "$T/src"; mkdir "$T/src"
    cp -r memsplit tui.py firmware.ps1 install.sh build.sh README.md "$T/src"
    sed -i "s/^VERSION=.*/VERSION=$1/" "$T/src/memsplit"
    "$T/src/build.sh"
    cp "$T"/src/dist/* "$T/release"; echo "v$1" >"$T/release/tag"
}
bad "$M" update; has "gh auth login"
release "$VERSION"; ok "$M" update; has "is up to date"
release 0.0.1; ok "$M" update; has "is up to date"
release 90.10.0
ok "$M" update --check; has "memsplit 90.10.0 is available"
ok "$M" version; has "memsplit $VERSION"
echo damage >>"$T/release/memsplit.tar.gz"; bad "$M" update; has "is damaged"
ok "$M" version; has "memsplit $VERSION"
release 90.10.0; ok "$M" update; has "Installed memsplit 90.10.0"
touch "$T/login"
release 90.11.0; ok "$M" update; has "Installed memsplit 90.11.0"
ok "$M" mine --dry-run; has "GPU 72 GB" # the config survived

echo "All tests passed."
