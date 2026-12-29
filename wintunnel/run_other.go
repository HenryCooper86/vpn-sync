//go:build !windows

package main

import (
	"fmt"
	"os"
)

// (what doesn't need Windows can be tested anywhere)
func run([]string) int {
	fmt.Fprintln(os.Stderr, "vpn-sync-tunnel: it runs on Windows")
	return codeMissing
}
