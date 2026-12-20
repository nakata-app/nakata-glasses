#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

cp -n Config.xcconfig.example Config.xcconfig 2>/dev/null || true
cp -n OpenVision/Config/Config.swift.example OpenVision/Config/Config.swift 2>/dev/null || true

for plist in OpenVision/Resources/Info.plist ios-export/*.plist; do
  if [ -f "$plist" ]; then
    plutil -lint "$plist"
  fi
done

for wf in .github/workflows/*.yml .github/workflows/*.yaml; do
  if [ -f "$wf" ]; then
    ruby -ryaml -e "YAML.load_file(ARGV[0])" "$wf"
  fi
done

xcodegen generate

SWIFT_FILES=()
while IFS= read -r -d '' f; do
  SWIFT_FILES+=("$f")
done < <(find OpenVision OpenVisionTests -name "*.swift" -print0 | sort -z)

if [ "${#SWIFT_FILES[@]}" -eq 0 ]; then
  echo "No Swift files found" >&2
  exit 1
fi

swiftc -parse "${SWIFT_FILES[@]}"
echo "verify-glasses: OK (${#SWIFT_FILES[@]} Swift files parsed, plists + workflows + xcodegen valid)"
