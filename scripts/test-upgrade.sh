#!/bin/bash
# Reproducible integration tests using production Swift services and owned local media.
set -euo pipefail
# Keep owned loopback fixtures independent of macOS system proxy settings.
export NO_PROXY=localhost,127.0.0.1
export no_proxy="$NO_PROXY"
TASK_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT="$(mktemp -d /tmp/tunely-upgrade-tests.XXXXXX)"
TEST_APP="$TEST_ROOT/UpgradeTests.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_APP/Contents/Resources" "$TEST_ROOT/output"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.xiajiaju.MusicConverter.Tests.UpgradeDemo</string>
<key>CFBundleExecutable</key><string>UpgradeTests</string>
<key>CFBundleName</key><string>UpgradeTests</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
ln -s "$TASK_ROOT/MusicConverter/Resources/Tools" "$TEST_APP/Contents/Resources/Tools"
for tool in yt-dlp ncmdump uv; do
    ln -s "$TASK_ROOT/MusicConverter/Resources/$tool" "$TEST_APP/Contents/Resources/$tool"
done
SOURCE_FILES=(
    "$TASK_ROOT"/MusicConverter/Models/*.swift
    "$TASK_ROOT"/MusicConverter/Utilities/*.swift
)
for name in ProcessRunner ToolManager ServiceError FFmpegService NcmdumpService AudioSeparatorService \
    LocalProcessingManager DirectDownloadManager BatchDownloadManager YtDlpService MusicLibraryStore \
    MetadataReader LocalSongSyncService MusicPlatformService; do
    SOURCE_FILES+=("$TASK_ROOT/MusicConverter/Services/$name.swift")
done
xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx14.0 \
    "${SOURCE_FILES[@]}" "$TASK_ROOT/Tests/UpgradeSmokeTests.swift" \
    -o "$TEST_APP/Contents/MacOS/UpgradeTests"
python3 "$TASK_ROOT/Tests/fixture_server.py" "$TEST_ROOT/fixtures" "$TEST_ROOT/port" \
    "$TASK_ROOT/MusicConverter/Resources/Tools/arm64/ffmpeg" &
SERVER_PID=$!
trap 'kill "$SERVER_PID" 2>/dev/null || true' EXIT
for _ in {1..100}; do
    if [ -f "$TEST_ROOT/port" ]; then break; fi
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then echo "Fixture server failed"; exit 1; fi
    sleep 0.1
done
TEST_PORT="$(cat "$TEST_ROOT/port")"
echo "Test artifacts: $TEST_ROOT"
"$TEST_APP/Contents/MacOS/UpgradeTests" "$TEST_ROOT/fixtures" "$TEST_ROOT/output" "http://127.0.0.1:$TEST_PORT" "${1:-all}"
