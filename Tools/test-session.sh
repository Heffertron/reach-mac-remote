#!/bin/zsh
# Runs the phone's session code against the Mac server, both on this Mac, with no UI.
set -e
cd "${0:a:h}/.."
out="${TMPDIR:-/tmp}/reach-session-test"; mkdir -p "$out"
sdk=$(xcrun --sdk macosx --show-sdk-path)
cp Tools/SessionTest/host.swift "$out/main.swift"
swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 -suppress-warnings -import-objc-header Companion/Companion-Bridging-Header.h \
  -o "$out/host" Shared/*.swift $(find Companion -name '*.swift' ! -path '*/Views/*') "$out/main.swift" &
swiftc -swift-version 5 -target arm64-apple-ios26.0-macabi -sdk "$sdk" -suppress-warnings \
  -Fsystem "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/lib/swift" -L "$sdk/System/iOSSupport/usr/lib/swift" \
  -o "$out/ReachSessionTest" Shared/*.swift PhoneShared/*.swift Phone/Session/*.swift Phone/Audio/SoundPlayer.swift Phone/Audio/MicStreamer.swift Tools/SessionTest/main.swift
wait
key=$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=')
"$out/host" "$key" 70 > "$out/host.log" 2>&1 &
host=$!
trap 'kill $host 2>/dev/null; defaults delete ReachSessionTest 2>/dev/null; defaults delete host 2>/dev/null; true' EXIT
for _ in {1..100}; do grep -q "host ready" "$out/host.log" && break; sleep 0.1; done
"$out/ReachSessionTest" "$key" "$(awk '/host ready/{print $3}' "$out/host.log")" "$(awk '/host ready/{print $4}' "$out/host.log")"
