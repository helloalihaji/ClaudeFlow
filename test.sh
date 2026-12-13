#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
TMP_BIN="$(mktemp -t claudeflow-tests)"
trap 'rm -f "$TMP_BIN"' EXIT

ARCH="$(uname -m)"
SOURCES=("$SCRIPT_DIR"/Sources/*.swift)
SOURCES=(${SOURCES:#*/Main.swift})

swiftc \
    -swift-version 6 \
    -warnings-as-errors \
    -parse-as-library \
    -target "${ARCH}-apple-macos14.0" \
    -framework AppKit \
    -framework SwiftUI \
    -framework ApplicationServices \
    -framework Carbon \
    -framework CoreGraphics \
    -framework IOKit \
    -framework QuartzCore \
    "${SOURCES[@]}" \
    "$SCRIPT_DIR/Tests/VerifyClaudeFlow.swift" \
    -o "$TMP_BIN"

"$TMP_BIN"
