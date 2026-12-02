#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

echo "==> Running SwiftLint (--strict)"
swiftlint lint --strict

echo "==> Running SwiftFormat (--lint .)"
swiftformat --lint .

echo "==> Running localization check (--strict)"
python3 Scripts/check-localization.py --strict

echo "==> Running lproj sync check (--check)"
python3 Scripts/sync-lproj.py --check

echo "==> Running KasetTests"
swift test -q --filter KasetTests --disable-xctest --no-parallel

echo "==> Running YouTubeAskCoreTests & APIExplorerTests"
swift test -q --filter 'YouTubeAskCoreTests|APIExplorerTests' --disable-xctest

echo "==> All CI checks passed!"
