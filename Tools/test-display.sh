#!/bin/zsh
# Runs the Mac app's display code on two made-up screens. The real ones keep their size.
set -e
cd "${0:a:h}/.."
out="${TMPDIR:-/tmp}/reach-display-test"
swiftc -swift-version 5 -target arm64-apple-macosx26.0 -suppress-warnings -import-objc-header Companion/Companion-Bridging-Header.h \
  -o "$out" Shared/Wire.swift Shared/Keys.swift Companion/Screen/DisplayManager.swift Tools/DisplayTest/main.swift
"$out"
