#!/usr/bin/env bash
# The trial's app, for the emulator only: trial/build.sh FOLDER (as build.sh's; arm64-v8a has to be built). FOLDER/trial.apk.
# (No Gradle: aapt2, javac, d8, zipalign, apksigner, with a key made for it.)
set -euo pipefail
cd "$(dirname "$0")"
work=$(cd "$1" && pwd); sdk=${ANDROID_HOME:-$HOME/Library/Android/sdk}; bt=$sdk/build-tools/36.1.0; jar=$sdk/platforms/android-36/android.jar
: "${JAVA_HOME:?}"
t=$work/trial; rm -rf "$t"; mkdir -p "$t/classes" "$t/apk/lib/arm64-v8a"
"$bt/aapt2" link -o "$t/base.apk" -I "$jar" --manifest AndroidManifest.xml --min-sdk-version 26 --target-sdk-version 36
find java -name '*.java' -print0 | xargs -0 "$JAVA_HOME/bin/javac" -nowarn --release 17 -cp "$jar" -d "$t/classes"
find "$t/classes" -name '*.class' -print0 | PATH="$JAVA_HOME/bin:$PATH" xargs -0 "$bt/d8" --min-api 26 --lib "$jar" --output "$t/apk"
cp "$work/out/arm64-v8a/libvpnsync-openvpn.so" "$t/apk/lib/arm64-v8a/"
cp ../../androidtunnel/out/jniLibs/arm64-v8a/libvpnsync-tunnel.so "$t/apk/lib/arm64-v8a/"
cp "$t/base.apk" "$t/all.apk"; ( cd "$t/apk" && zip -q -r "$t/all.apk" classes.dex lib )
"$bt/zipalign" -f -P 16 4 "$t/all.apk" "$t/aligned.apk"
[ -f "$work/trial.jks" ] || "$JAVA_HOME/bin/keytool" -genkeypair -keystore "$work/trial.jks" -storepass trial-only -alias trial -keyalg RSA -keysize 2048 -validity 30 -dname CN=trial 2>/dev/null
PATH="$JAVA_HOME/bin:$PATH" "$bt/apksigner" sign --ks "$work/trial.jks" --ks-pass pass:trial-only --out "$work/trial.apk" "$t/aligned.apk"
echo "built: $work/trial.apk"
