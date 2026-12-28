#!/bin/bash
# Builds montra and installs it for this Mac: scripts/install.sh [folder for the command, ~/.local/bin if not given]
# With --back, goes back to the build installed before the current one: scripts/install.sh --back [folder]
#
# Each build is a folder of its own in ../share/montra/builds, and the command is a link to one of them. So a montra that is
# running keeps its files, and the switch is all or nothing. The merge queue runs this after every landing: it must bear
# being run again.
set -euo pipefail
back=""
if [ "${1:-}" = --back ]; then back=1; shift; fi
to="${1:-$HOME/.local/bin}"
mkdir -p "$to"
to="$(cd "$to" && pwd -P)"
cd "$(dirname "$0")/.."
share="$(dirname "$to")/share/montra" builds="$(dirname "$to")/share/montra/builds"
mkdir -p "$builds"

current() { if [ -L "$to/montra" ]; then basename "$(dirname "$(dirname "$(readlink "$to/montra")")")"; fi; }
# The names start with the time, so they sort by age.
all() { find "$builds" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -exec basename {} \; | sort; }
use() {
  ln -sfn "$builds/$1/bin/montra" "$to/.montra-new"
  mv -f "$to/.montra-new" "$to/montra"
  echo "montra $("$to/montra" --version) is in $to"
}

if [ -n "$back" ]; then
  now="$(current)"
  before="$(all | awk -v now="$now" '$0 < now' | tail -1)"
  if [ -z "$now" ] || [ -z "$before" ]; then echo "install: no earlier build in $builds" >&2; exit 1; fi
  use "$before"
  exit 0
fi

swift build -c release --product montra
commit="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
if [ -n "$(git status --porcelain 2>/dev/null)" ]; then commit="$commit with changes"; fi
name="$(date -u +%Y%m%d-%H%M%S)-${commit%% *}-$$"
new="$builds/.$name"
trap 'rm -rf "$new"' EXIT
mkdir -p "$new/bin" "$new/share/montra"
cp .build/release/montra "$new/bin/montra"
cp -R frames models "$new/share/montra/"
# montra has none of its own until one is promoted.
if [ -d motions ]; then cp -R motions "$new/share/montra/"; fi
# What `montra --version` adds. Not in the binary: every slide is drawn again when that changes.
echo "$commit" > "$new/share/montra/build"
mv "$new" "$builds/$name"
use "$name"

# Where these were before each build had a folder.
rm -rf "$share/frames" "$share/models" "$share/motions"
# The last five stay, and any that still runs.
all | sed -e :a -e '$d;N;2,5ba' -e 'P;D' | while read -r old; do
  if [ "$old" != "$name" ] && ! lsof -t "$builds/$old/bin/montra" >/dev/null 2>&1; then rm -rf "${builds:?}/$old"; fi
done
case ":$PATH:" in *":$to:"*) ;; *) echo "Add $to to your PATH to run it by name." ;; esac
