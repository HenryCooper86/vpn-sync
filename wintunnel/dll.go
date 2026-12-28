package main

import _ "embed"

// WireGuard's driver, as WireGuard signed it: fetch-dll.sh gets it and looks at these too.
const (
	dllName        = "wireguard.dll"
	dllSHA256amd64 = "b1b85e072c45d81358be29d94c599dc76652f912be8c0f0a41e2d5d89a6461d3"
	dllSHA256arm64 = "75bcdc025d6c00e8315af5d62b869d760ca6a253fc82d70f146e789f059a3e0c"
)

// Its licence, which goes wherever it goes.
//
//go:embed wireguard-dll-LICENSE.txt
var dllLicence []byte

// The licences of what is compiled into this program, which ask to go wherever it goes. TestNotices compares them with what is.
//
//go:embed vpn-sync-tunnel-LICENSES.txt
var notices []byte
