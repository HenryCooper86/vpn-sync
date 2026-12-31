//go:build !linux

package core

func mtuOf(int) int { return usualMTU }
