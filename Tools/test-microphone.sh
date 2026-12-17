#!/bin/zsh
set -e
cd "${0:a:h}/.."
out="${TMPDIR:-/tmp}/reach-microphone-test"
clang -Wall -Wextra -O1 -fsanitize=address,undefined -framework CoreFoundation -framework CoreAudio \
  -o "$out" Microphone/ReachMicrophone.c Tools/test-microphone.c
"$out"
