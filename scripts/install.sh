#!/bin/bash
# Builds montra and puts it in ~/.local/bin, or in the folder given: scripts/install.sh /usr/local/bin
set -euo pipefail
cd "$(dirname "$0")/.."
to="${1:-$HOME/.local/bin}"
swift build -c release --product montra
mkdir -p "$to"
# A new file, not a copy over the old one: macOS kills a running or cached binary whose bytes change.
cp .build/release/montra "$to/.montra-new" && mv -f "$to/.montra-new" "$to/montra"
echo "montra $("$to/montra" --version) is in $to"
case ":$PATH:" in *":$to:"*) ;; *) echo "Add $to to your PATH to run it by name." ;; esac
