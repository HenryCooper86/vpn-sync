#!/usr/bin/env bash
# Builds the small app that check/emulator.sh connects with: check/app.sh LIBRARY OUTPUT.apk [ANOTHER.so]
# (No Gradle: aapt2, javac, d8, zipalign, apksigner, with a key made for it.) Needs JAVA_HOME and Android's SDK.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
: "${JAVA_HOME:?}"
library=$1 to=$2 other=${3:-}
sdk=${ANDROID_HOME:-$HOME/Library/Android/sdk}
newest() { printf '%s\n' "$@" | sort -V | tail -n 1; }
bt=$(newest "$sdk"/build-tools/*) jar=$(newest "$sdk"/platforms/android-*)/android.jar
export PATH=$JAVA_HOME/bin:$PATH
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/classes" "$t/apk/lib/arm64-v8a"
# (--debug-mode: emulator.sh puts files into the app and reads them with run-as, which Android only allows for one that can be debugged)
"$bt/aapt2" link -o "$t/all.apk" -I "$jar" --manifest "$here/app/AndroidManifest.xml" --min-sdk-version 26 --target-sdk-version 36 --debug-mode
find "$here/app/java" -name '*.java' -print0 | xargs -0 javac -nowarn --release 17 -cp "$jar" -d "$t/classes"
find "$t/classes" -name '*.class' -print0 | xargs -0 "$bt/d8" --min-api 26 --lib "$jar" --output "$t/apk"
cp "$library" "$t/apk/lib/arm64-v8a/libvpnsync-openvpn.so"
[ -z "$other" ] || cp "$other" "$t/apk/lib/arm64-v8a/libvpnsync-tunnel.so"
( cd "$t/apk" && zip -q -r "$t/all.apk" classes.dex lib )
"$bt/zipalign" -f -P 16 4 "$t/all.apk" "$t/aligned.apk"
keytool -genkeypair -keystore "$t/key.jks" -storepass only-here -alias check -keyalg RSA -keysize 2048 -validity 30 -dname CN=check 2>/dev/null
"$bt/apksigner" sign --ks "$t/key.jks" --ks-pass pass:only-here --v4-signing-enabled false --out "$to" "$t/aligned.apk"
echo "built: $to"
