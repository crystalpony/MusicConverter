#!/bin/bash
# Fetch the pinned Intel FFmpeg build; keep large vendor executables out of Git.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TOOL="$PROJECT_DIR/MusicConverter/Resources/Tools/x86_64/ffmpeg"
RAW_SHA=ebdddc936f61e14049a2d4b549a412b8a40deeff6540e58a9f2a2da9e6b18894
SIGNED_SHA=c3600fa7d36f36907cb00391ada99c38c61a4ad1526369be34db4bd5c4d82ad3
if [ -f "$TOOL" ]; then
  EXISTING_SHA=$(shasum -a 256 "$TOOL" | awk '{print $1}')
  if [ "$EXISTING_SHA" = "$RAW_SHA" ] || [ "$EXISTING_SHA" = "$SIGNED_SHA" ]; then
    echo "Pinned Intel FFmpeg already prepared"
    exit 0
  fi
fi
TEMP_DIR=$(mktemp -d /tmp/tunely-release-tools.XXXXXX)
trap 'rm -rf "$TEMP_DIR"' EXIT
curl --fail --location --retry 3 --silent --show-error   https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-x64.gz   --output "$TEMP_DIR/ffmpeg.gz"
printf '%s  %s\n' 929b375c1182d956c51f7ac25e0b2b0411fb01f6f407aa15c9758efeb4242106 "$TEMP_DIR/ffmpeg.gz" | shasum -a 256 -c -
gzip -dc "$TEMP_DIR/ffmpeg.gz" > "$TEMP_DIR/ffmpeg"
printf '%s  %s\n' "$RAW_SHA" "$TEMP_DIR/ffmpeg" | shasum -a 256 -c -
chmod +x "$TEMP_DIR/ffmpeg"
mkdir -p "$(dirname "$TOOL")"
mv "$TEMP_DIR/ffmpeg" "$TOOL"
echo "Pinned Intel FFmpeg prepared"
