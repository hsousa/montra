#!/bin/bash
# Builds montra and puts it in ~/.local/bin, with its frames and 3D models in ~/.local/share/montra, or in the folder given: scripts/install.sh /usr/local/bin
set -euo pipefail
cd "$(dirname "$0")/.."
to="${1:-$HOME/.local/bin}"
swift build -c release --product montra
mkdir -p "$to"
# A new file, not a copy over the old one: macOS kills a running or cached binary whose bytes change.
cp .build/release/montra "$to/.montra-new" && mv -f "$to/.montra-new" "$to/montra"
# Next to bin, where montra looks for them. Only its own folders are replaced.
share="$(cd "$to/.." && pwd)/share/montra"
mkdir -p "$share" && rm -rf "$share/frames" "$share/models" "$share/motions" && cp -R frames models "$share/"
# montra has none of its own until one is promoted.
if [ -d motions ]; then cp -R motions "$share/"; fi
echo "montra $("$to/montra" --version) is in $to"
case ":$PATH:" in *":$to:"*) ;; *) echo "Add $to to your PATH to run it by name." ;; esac
