#!/bin/bash
# Needs XcodeGen: brew install xcodegen
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate --quiet
xcodebuild -quiet -project Sprout.xcodeproj -scheme Sprout -destination "generic/platform=iOS Simulator" -derivedDataPath build/dd build-for-testing
