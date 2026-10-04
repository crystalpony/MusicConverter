#!/bin/bash
# Build a separate, locally signed Apple-silicon trial without replacing the installed app.
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEMO_OUTPUT="${1:-$HOME/Downloads/Tunely-2.4.0-Demo-$(date +%Y%m%d-%H%M%S)}"
if [ -e "$DEMO_OUTPUT/Tunely 2.4.0 Demo.app" ] || [ -e "$DEMO_OUTPUT/Tunely-2.4.0-Demo.zip" ]; then
    echo "Output already exists; choose a new directory: $DEMO_OUTPUT" >&2
    exit 1
fi
mkdir -p "$DEMO_OUTPUT"
DEMO_BUILD="$(mktemp -d /tmp/tunely-demo-build.XXXXXX)"
cd "$TASK_ROOT"
bash scripts/prepare-release-tools.sh
xcodebuild build -scheme MusicConverter -configuration Release -arch arm64 \
    -derivedDataPath "$DEMO_BUILD" \
    PRODUCT_NAME='Tunely 2.4.0 Demo' \
    PRODUCT_BUNDLE_IDENTIFIER=com.xiajiaju.MusicConverter.v240.UpgradeDemo \
    INFOPLIST_KEY_CFBundleDisplayName='Tunely 2.4.0 Demo' \
    CODE_SIGNING_ALLOWED=NO > "$DEMO_OUTPUT/build.log" 2>&1
DEMO_APP="$DEMO_OUTPUT/Tunely 2.4.0 Demo.app"
STAGED_APP="$DEMO_BUILD/Build/Products/Release/Tunely 2.4.0 Demo.app"
# Sign outside iCloud Desktop: Finder may attach metadata during synchronization.
xattr -cr "$STAGED_APP"
codesign --force --deep --sign - "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"
ditto --norsrc --noextattr "$STAGED_APP" "$DEMO_APP"
/usr/bin/xattr -d com.apple.FinderInfo "$DEMO_APP" 2>/dev/null || true
codesign --verify --deep --strict "$DEMO_APP"
ditto -c -k --norsrc --noextattr --keepParent "$STAGED_APP" "$DEMO_OUTPUT/Tunely-2.4.0-Demo.zip"
shasum -a 256 "$DEMO_OUTPUT/Tunely-2.4.0-Demo.zip" > "$DEMO_OUTPUT/SHA256.txt"
echo "Demo app: $DEMO_APP"
echo "Demo zip: $DEMO_OUTPUT/Tunely-2.4.0-Demo.zip"
