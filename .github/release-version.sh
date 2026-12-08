#!/usr/bin/env bash
# The release jobs of the Android, Windows and Linux app: the tag (vX.Y.Z, from the environment, never pasted into a
# script) must be the Mac app's version, which the Gradle build also reads. Sets `version` for the later steps.
set -euo pipefail
[[ "$TAG" =~ ^v([0-9]+(\.[0-9]+){1,3})$ ]] || { echo "::error::the tag '$TAG' isn't a version tag (vX.Y.Z)"; exit 1; }
v="${BASH_REMATCH[1]}"
app=$(sed -n 's|.*<key>CFBundleShortVersionString</key>[[:space:]]*<string>\([0-9.]*\)</string>.*|\1|p' app/Info.plist | head -n 1)
[ "$app" = "$v" ] || { echo "::error::the tag is $TAG but app/Info.plist says '$app'"; exit 1; }
echo "version=$v" >> "$GITHUB_ENV"
