//go:build !linux || android

package main

import (
	"fmt"
	"os"
)

func main() {
	fmt.Fprintln(os.Stderr, "try needs Linux (a tun and ip)")
	os.Exit(2)
}
