#!/bin/zsh
# Runs the phone's input and layout logic on this Mac.
set -e
cd "${0:a:h}/.."
out="${TMPDIR:-/tmp}/reach-phone-test"
swiftc -swift-version 5 -suppress-warnings -o "$out" Shared/Wire.swift Shared/Keys.swift Phone/Input/TouchReader.swift Phone/Input/ScreenGeometry.swift \
  Phone/Input/KeyboardPlan.swift Phone/Workspace/WorkspaceLayout.swift Phone/Session/PointerModel.swift Tools/PhoneTest/main.swift
"$out"
