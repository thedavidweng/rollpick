#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
test -d Sources/RollpickApp
pattern='^([^/"]*;)?[[:blank:]]*(@[[:alnum:]_]+[[:blank:]]+)*((public|package|internal|fileprivate|private)[[:blank:]]+)?import[[:blank:]]+((typealias|struct|class|enum|protocol|let|var|func)[[:blank:]]+)?SwiftUI([^[:alnum:]_]|$)'
if grep -R -n -E --include='*.swift' "$pattern" Sources/RollpickApp; then
  echo "RollpickApp must not import SwiftUI." >&2
  exit 1
else
  status=$?
  if [ "$status" -ne 1 ]; then
    exit "$status"
  fi
fi
