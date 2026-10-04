#!/bin/bash
# Reject host-specific CLI dependencies before packaging a public app.
set -euo pipefail
RESOURCES="${1:?Usage: verify-release-tools.sh APP_RESOURCES}"
for arch in arm64 x86_64; do
  lipo "$RESOURCES/Tools/$arch/ffmpeg" -verify_arch "$arch"
done
lipo "$RESOURCES/ncmdump" -verify_arch arm64 x86_64
lipo "$RESOURCES/yt-dlp" -verify_arch arm64 x86_64
for executable in "$RESOURCES"/Tools/*/ffmpeg "$RESOURCES/ncmdump" "$RESOURCES/yt-dlp" "$RESOURCES/uv"; do
  test -x "$executable"
  if otool -L "$executable" | awk '/^\t/ {print $1}' | grep -Ev '^(/System/Library/|/usr/lib/|$)' ; then
    echo "Unexpected external dependency: $executable" >&2
    exit 1
  fi
done
echo "Portable release tools verified"
