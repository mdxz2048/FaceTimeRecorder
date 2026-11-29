#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export PATH="/opt/homebrew/bin:$PATH"
IDENTITY="${FR_SIGN_IDENTITY:-}"
CONFIGURATION="${1:-Debug}"
if [ -z "$IDENTITY" ]; then
  if [ "$CONFIGURATION" = Release ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/{print $2; exit}')"
    if [ -z "$IDENTITY" ]; then
      print -u2 '正式构建需要 Developer ID Application 证书；当前只有开发证书时不会生成发布包。'
      exit 1
    fi
  else
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/{print $2; exit}')"
  fi
fi
[ -z "$IDENTITY" ] && IDENTITY="-"
xcodegen generate
xcodebuild -project FaceTimeRecorder.xcodeproj \
  -scheme FaceTimeRecorder -configuration "$CONFIGURATION" \
  -derivedDataPath build CODE_SIGN_IDENTITY="$IDENTITY" build
