#!/bin/bash
# gradlew with what's given, again after a minute when a download failed (Maven Central answers "429 Too Many Requests"
# to GitHub's runners now and then). What was downloaded stays, so a try goes on from there. Anything else that fails,
# a test for one, fails at once.
set -uo pipefail
log=$(mktemp)
for try in 1 2 3 4; do
	./gradlew --console=plain "$@" 2>&1 | tee "$log"
	rc=${PIPESTATUS[0]}
	[ "$rc" -ne 0 ] || exit 0
	[ $try -lt 4 ] && grep -qE 'Could not (GET|HEAD|resolve|download)|Received status code (429|5[0-9][0-9])|Too Many Requests|Read timed out|Connection reset' "$log" || exit "$rc"
	echo "::warning::a download failed (try $try): again in a minute"; sleep 60
done
