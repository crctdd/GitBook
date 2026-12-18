#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
folder="$PWD/.work/preflight"
bundle="$folder/GitBookCredential.app"
exe="$bundle/Contents/MacOS/GitBookCredential"
if [[ ! -x "$exe" ]]; then
    mkdir -p "$bundle/Contents/MacOS"
    /usr/bin/swiftc Scripts/LocalCredential.swift -o "$exe"
    cat > "$bundle/Contents/Info.plist" <<'INFO'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.starleaf.explore.oauth.build</string>
<key>CFBundleExecutable</key><string>GitBookCredential</string>
<key>CFBundleName</key><string>GitBookCredential</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
INFO
    /usr/bin/codesign --force --sign - "$bundle"
fi
exec "$exe" "$1"
