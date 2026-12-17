#!/bin/bash
# The Android launcher icon, from VPN Sync's picture (app/make-icon.swift). Needs a Mac.
#
#   scripts/android-icon.sh         the app's own icon, from app/logo.png, into androidApp/src/main/res (kept in git)
#   scripts/android-icon.sh --mine  an icon from your picture, app/logo.local.png, as the Mac app uses it, into
#                                   androidApp/local-icon (kept out of git). Builds take it with vpnsync.icon=mine
#                                   in multiplatform/local.properties.
set -euo pipefail
cd "$(dirname "$0")/../../app"
android=../multiplatform/androidApp
case "${1:-}" in
    "") to=$android/src/main/res; official=(--official) ;;
    --mine) [ -f logo.local.png ] || { echo "no picture at app/logo.local.png" >&2; exit 1; }
        to=$android/local-icon/res; official=() ;;
    *) echo "usage: scripts/android-icon.sh [--mine]" >&2; exit 2 ;;
esac
mkdir -p "$to/mipmap-xxxhdpi" "$to/mipmap-anydpi-v26"
swift make-icon.swift "${official[@]}" --android "$to/mipmap-xxxhdpi/ic_launcher_background.png"
# the picture is the whole icon: nothing in front of it, and no one-colour version
for n in ic_launcher ic_launcher_round; do
    cat > "$to/mipmap-anydpi-v26/$n.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<!-- VPN Sync's picture as one layer, drawn by app/make-icon.swift (multiplatform/scripts/android-icon.sh). -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@android:color/transparent" />
</adaptive-icon>
XML
done
echo "wrote ${to#../multiplatform/}"
