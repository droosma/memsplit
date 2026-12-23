#!/usr/bin/env bash
# Makes the release files in dist/.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
rm -rf dist
mkdir dist
tar -czf dist/memsplit.tar.gz --owner=0 --group=0 --transform 's,^,memsplit/,' memsplit tui.py firmware.ps1 install.sh README.md
(cd dist && sha256sum memsplit.tar.gz >memsplit.tar.gz.sha256)
