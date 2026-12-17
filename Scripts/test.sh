#!/bin/zsh
# Runs the tests.
# Usage: Scripts/test.sh [module name | App]   (without an argument, it runs all tests)
# Use this script and not `swift test`. With Command Line Tools, SwiftPM sometimes does not find the Swift Testing
# macro plugin. Thus this script supplies its path.
set -o pipefail
root=${0:A:h:h}
plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
flags=()
[[ -d $plugins ]] && flags=(-Xswiftc -plugin-path -Xswiftc $plugins)

run() {
  local package=$1; shift
  # The linker gives warnings about two search paths that Command Line Tools do not have. The script hides only
  # these.
  (cd "$root/$package" && swift test $flags "$@" 2>&1) | grep --line-buffered -v "ld: warning: search path '/Library/Developer/CommandLineTools"
}

case ${1:-all} in
  # The app tests run one at a time, because only one panel can have the keyboard.
  all) run Packages/Toolkit && run App --no-parallel ;;
  App) run App --no-parallel ;;
  *) run Packages/Toolkit --filter "^${1}Tests\." ;;
esac
