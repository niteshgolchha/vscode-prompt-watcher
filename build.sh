#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
mkdir -p PromptWatcher.app/Contents/MacOS
cp .build/release/PromptWatcher PromptWatcher.app/Contents/MacOS/PromptWatcher
chmod +x PromptWatcher.app/Contents/MacOS/PromptWatcher

# Sign with a stable local identity so the Accessibility grant survives rebuilds.
# See: security find-identity -v -p codesigning
codesign --force --deep --sign "PromptWatcherLocalSign" PromptWatcher.app

echo "Built and signed PromptWatcher.app"
