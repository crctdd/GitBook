#!/bin/bash
# Use only temporary files and a dummy value. Never consult a developer's Keychain.
set -euo pipefail
umask 077
script="$(cd "$(dirname "$0")" && pwd)/configure-oauth.sh"
work="$(mktemp -d)"
trap 'find "$work" -depth -delete' EXIT
export SRCROOT="$work" TARGET_BUILD_DIR="$work/out" UNLOCALIZED_RESOURCES_FOLDER_PATH=GitBook.app
out="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$out" "$work/.work"
export GITBOOK_OAUTH_SECRET_FILE="$work/input"
printf '%s' 'build-test-only' > "$GITBOOK_OAUTH_SECRET_FILE"
configure() { PLATFORM_NAME="$1" CONFIGURATION="$2" /bin/bash "$script"; }
secret="$out/GitBookOAuth.dat"
id="$out/GitBookOAuthClientID.txt"
configure iphonesimulator Debug
test ! -s "$id" && test ! -s "$secret" || exit 1
if configure iphoneos Release >/dev/null 2>&1; then exit 1; fi
printf '%s\n' 'test-id' > "$work/.work/oauth-client-id"
configure iphoneos Release
cmp -s "$GITBOOK_OAUTH_SECRET_FILE" "$secret"
test "$(cat "$id")" = test-id
configure iphonesimulator Release
test ! -s "$secret"
test "$(cat "$id")" = test-id
unset GITBOOK_OAUTH_SECRET_FILE
configure iphoneos Debug
test ! -s "$secret"
if configure iphoneos Release >/dev/null 2>&1; then exit 1; fi
echo "OAuth build configuration tests passed."
