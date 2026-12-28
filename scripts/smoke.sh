#!/bin/bash
# Captures the example app on a real simulator of its own, part of it twice, and checks the images. Run it by hand: `swift test` uses a
# fake `simctl`. With the path of a montra it tries that one, otherwise it builds one. Needs XcodeGen and jq. Everything it makes is in .montra/dev/smoke, except the simulator, which it deletes.
set -euo pipefail
montra=""
if [ -n "${1:-}" ]; then
    [ -x "$1" ] || { echo "smoke: no montra at $1" >&2; exit 64; }
    montra="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
fi
cd "$(dirname "$0")/.."
repo="$PWD" work="$PWD/.montra/dev/smoke"
for tool in xcodegen jq; do command -v "$tool" >/dev/null || { echo "smoke: needs $tool: brew install $tool" >&2; exit 4; }; done
fail() { echo "smoke: FAILED: $*. The images are in $work/Example/.montra/raw" >&2; exit 1; }

# A copy, so that captures made in Example stay as they are. Its build is kept, which makes the next time faster.
mkdir -p "$work/Example"
rsync -a --delete --exclude build --exclude .montra --exclude '*.xcodeproj' Example/ "$work/Example/"
rm -rf "$work/Example/.montra"
# Its own store too: nothing captured before can stand in, and montra's own UI test is built.
export MONTRA_STORE="$work/store"
rm -rf "$MONTRA_STORE"
if [ -z "$montra" ]; then swift build -c release --product montra; montra="$repo/.build/release/montra"; fi

udid=""
trap '[ -z "$udid" ] || { xcrun simctl shutdown "$udid" 2>/dev/null || true; xcrun simctl delete "$udid"; }' EXIT
trap 'exit 130' INT TERM
type="$(jq -r .devices.iphone.simulator Example/screenshots/montra.json)"
udid="$(xcrun simctl create "montra smoke $$" "$type")"

# One screen by launch arguments, one with a named part, one by steps; both appearances, two languages.
manifest="$work/Example/.montra/raw/manifest.json"
capture() {
    "$montra" capture --project "$work/Example" --simulator "iphone=$udid" --devices iphone \
        --screens week,list,reminder --all "$@" || fail "montra capture failed"
}
is() { jq -e "$2" "$manifest" >/dev/null || fail "$1"; }

capture --locales en,ja
is "expected 12 images" '.images | length == 12'
is "an image isn't 1320x2868" '.images | all(.width == 1320 and .height == 2868)'
is "the part of a screen wasn't found" '[.images[] | select(.screen == "list") | .parts.fern] | length == 4 and all(length == 4 and .[2] > 0 and .[3] > 0)'
is "two screens, languages or appearances look the same" '[.images[].pixels] | unique | length == 12'
cp "$manifest" "$work/first.json"

# One language is enough to see whether two runs agree.
capture --locales ja --skip-build
# `retake` says a take differed, though too little to see.
changed="$(jq -r --slurpfile first "$work/first.json" '($first[0].images | map({(.path): .pixels}) | add) as $before | .images[] | select(.pixels != $before[.path]) | .path' "$manifest")"
[ -z "$changed" ] || fail "the second run drew something else: $(echo $changed)"
echo "smoke: passed. 12 images, 6 of them twice; $(jq '[.images[] | select(.retake)] | length' "$manifest") differed too little to see. Look at them in $work/Example/.montra/raw"
