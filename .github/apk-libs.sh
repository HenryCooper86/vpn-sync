#!/usr/bin/env bash
# The native libraries in each APK, and an error when one has WireGuard's command-line tools, which are GPL and which
# neither app uses: its Android library brings them along (libwg.so is wg, libwg-quick.so is wg-quick), and the build files
# leave them out. CI's multiplatform job runs this, and the release's before the APKs go up.
#   apk-libs.sh <file.apk>...
set -euo pipefail
[ $# -gt 0 ] || { echo "apk-libs: no APK given" >&2; exit 1; }
bad=0
for apk in "$@"; do
	names=$(unzip -Z1 "$apk")
	echo "$apk"
	grep '\.so$' <<< "$names" | sed 's/^/  /' || true
	if grep -qE '(^|/)libwg(-quick)?\.so$' <<< "$names"; then
		echo "::error::$apk has WireGuard's GPL tools in it (libwg.so, libwg-quick.so): leave them out in its build.gradle.kts, packaging"
		bad=1
	fi
done
exit $bad
