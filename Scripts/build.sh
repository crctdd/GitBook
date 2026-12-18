#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .work
xcodegen generate
xcodebuild -project GitBook.xcodeproj -scheme GitBook -destination "${DESTINATION:-generic/platform=iOS Simulator}" -derivedDataPath "$PWD/.work/DD" -quiet "$@"
