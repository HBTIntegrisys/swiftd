#!/bin/zsh
# Runs the tests that need no internet connection.
set -euo pipefail
cd "${0:A:h}"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -O -target $(uname -m)-apple-macos13.0 Sources/Core/*.swift Tests/*.swift -o "$work/tests"
"$work/tests" offline
