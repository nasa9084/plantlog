#!/bin/bash
# Build the app for the newest iPhone simulator, run Tests/Screenshots and put the pictures in build/screens/
set -euo pipefail

udid=$(xcrun simctl list devices available -j | jq -r '
  [.devices | to_entries[] | select(.key | test("iOS-[0-9]+-[0-9]+$")) | select(any(.value[]; .name | startswith("iPhone")))]
  | sort_by(.key | capture("iOS-(?<a>[0-9]+)-(?<b>[0-9]+)") | [(.a | tonumber), (.b | tonumber)])
  | last | .value | map(select(.name | startswith("iPhone"))) | first | .udid')
mkdir -p build

status=0
xcodebuild \
  -project Plantlog.xcodeproj \
  -scheme Plantlog \
  -destination "id=$udid" \
  -derivedDataPath build/DerivedData \
  -resultBundlePath build/screens.xcresult \
  test > build/xcodebuild.log 2>&1 || status=$?
grep -E "(error:|warning: .*App/Sources|Test Case .*(passed|failed)|TEST (SUCCEEDED|FAILED|BUILD FAILED))" build/xcodebuild.log | sort -u || true
[ "$status" -eq 0 ] || tail -30 build/xcodebuild.log

# The pictures of a failed run help too
if [ -d build/screens.xcresult ]; then
  mkdir -p build/screens
  xcrun xcresulttool export attachments --path build/screens.xcresult --output-path build/attachments || true
  if [ -f build/attachments/manifest.json ]; then
    jq -r '.[].attachments[] | [.exportedFileName, .suggestedHumanReadableName] | @tsv' build/attachments/manifest.json \
      | while IFS=$'\t' read -r file name; do
          base="${name%%_*}"
          # Xcode adds attachments of its own for failures, with names that cannot be uploaded
          base=$(printf '%s' "${base%.*}" | tr -d '":<>|*?/`')
          cp "build/attachments/$file" "build/screens/$base.${file##*.}"
        done
  fi
fi
exit "$status"
