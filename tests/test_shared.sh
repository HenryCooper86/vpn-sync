#!/bin/bash
# Builds and runs the tests of shared/ in a temporary folder.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-tests.XXXXXX")
swiftc -swift-version 5 -parse-as-library -o "$out/t" tests/test_shared.swift shared/*.swift
for tz in Asia/Shanghai America/Santiago Pacific/Kiritimati; do TZ=$tz "$out/t" | grep -vE '^ok' | sed "s#^#$tz: #"; done
