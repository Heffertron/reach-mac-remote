#!/bin/zsh
# Builds the Mac server with a pretend phone and runs both on this Mac.
set -e
cd "${0:a:h}/.."
out="${TMPDIR:-/tmp}/reach-host-test"
mkdir -p "$out"
swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 -suppress-warnings \
  -import-objc-header Companion/Companion-Bridging-Header.h -o "$out/ReachHostTest" \
  Shared/*.swift $(find Companion -name '*.swift' ! -path '*/Views/*') Tools/HostTest/main.swift
"$out/ReachHostTest"
