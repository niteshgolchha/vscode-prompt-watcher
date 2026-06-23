#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
mkdir -p PromptWatcher.app/Contents/MacOS
cp .build/release/PromptWatcher PromptWatcher.app/Contents/MacOS/PromptWatcher
chmod +x PromptWatcher.app/Contents/MacOS/PromptWatcher

echo "Built PromptWatcher.app"
