#!/bin/bash
# Builds and runs the tests of the iPhone app's own logic in a temporary folder: the files of
# ios/VPNSyncPhone that only need Foundation (no UIKit, SwiftUI or NIO), with shared/.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-tests.XXXXXX")
P=ios/VPNSyncPhone
swiftc -swift-version 5 -parse-as-library -o "$out/t" tests/test_ios.swift shared/*.swift \
	$P/Model/{ServerConfig,ToolOutput,ProfileFiles,DemoAnswers,Sample,BackupSeal,TvSender}.swift $P/SSH/{SSHTypes,PortMemory}.swift
for tz in Asia/Shanghai America/Santiago Pacific/Kiritimati; do TZ=$tz "$out/t" | grep -vE '^ok' | sed "s#^#$tz: #"; done
