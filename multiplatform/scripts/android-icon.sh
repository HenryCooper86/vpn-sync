#!/bin/bash
# The Android launcher icon, from the drawing of the Mac and iPhone icon (app/make-icon.swift). Needs a Mac.
#
#   scripts/android-icon.sh         the app's own icon, into androidApp/src/main/res (kept in git)
#   scripts/android-icon.sh --mine  an icon from your picture, app/logo.local.png, as the Mac app and the iPhone's
#                                   AppIconLocal use it, into androidApp/local-icon (kept out of git). Builds take it
#                                   with vpnsync.icon=mine in multiplatform/local.properties.
set -euo pipefail
cd "$(dirname "$0")/../../app"
android=../multiplatform/androidApp
case "${1:-}" in
    "") to=$android/src/main/res; back=background ;;
    --mine) to=$android/local-icon/res; back=picture ;;
    *) echo "usage: scripts/android-icon.sh [--mine]" >&2; exit 2 ;;
esac
mkdir -p "$to/mipmap-xxxhdpi"
swift make-icon.swift --android "$back" "$to/mipmap-xxxhdpi/ic_launcher_background.png"
if [ "$back" = background ]; then
    swift make-icon.swift --android foreground "$to/mipmap-xxxhdpi/ic_launcher_foreground.png"
    echo "wrote androidApp/src/main/res/mipmap-xxxhdpi"
else
    # the picture is the whole icon: nothing in front of it, and no one-colour version
    mkdir -p "$to/mipmap-anydpi-v26"
    for n in ic_launcher ic_launcher_round; do
        cat > "$to/mipmap-anydpi-v26/$n.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@android:color/transparent" />
</adaptive-icon>
XML
    done
    echo "wrote androidApp/local-icon; put vpnsync.icon=mine in multiplatform/local.properties to build with it"
fi
