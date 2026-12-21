#!/bin/bash
# Never print OAuth values. Refresh both outputs even when reusing a build directory.
set -euo pipefail
umask 077
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
destination="$resources/GitBookOAuth.dat"
identifier="$resources/GitBookOAuthClientID.txt"
helper="$SRCROOT/.work/preflight/GitBookCredential.app/Contents/MacOS/GitBookCredential"
: > "$destination"
: > "$identifier"
if [[ -f "$SRCROOT/.work/oauth-client-id" ]]; then
    id="$(cat "$SRCROOT/.work/oauth-client-id")"
    if [[ ! "$id" =~ ^[a-zA-Z0-9._-]{1,64}$ ]]; then
        echo 'error: Invalid OAuth client ID. See README.md.'
        exit 1
    fi
    printf '%s' "$id" > "$identifier"
fi

# Simulator builds support guest browsing and Device Flow, never the client secret.
if [[ "$PLATFORM_NAME" != iphoneos ]]; then exit 0; fi

if [[ -s "$identifier" ]]; then
    if [[ -x "$helper" ]]; then
        "$helper" export "$destination"
    elif [[ -n "${GITBOOK_OAUTH_SECRET_FILE:-}" ]]; then
        test -s "$GITBOOK_OAUTH_SECRET_FILE"
        /usr/bin/install -m 600 "$GITBOOK_OAUTH_SECRET_FILE" "$destination"
    fi
fi
if [[ "$CONFIGURATION" == Release && "${CODE_SIGNING_ALLOWED:-YES}" != NO && ! -s "$destination" ]]; then
    echo 'error: Configure GitBook web OAuth for this device build first. See README.md.'
    exit 1
fi
