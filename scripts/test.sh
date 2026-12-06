#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -parse-as-library -swift-version 6 Sources/Yinji/Agents.swift Sources/Yinji/Library.swift Tests/Smoke.swift -o "$out/smoke"
"$out/smoke"
