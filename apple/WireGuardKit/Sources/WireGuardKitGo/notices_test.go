package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// The licences that go with the tunnel extension are those of what is compiled into it, each in the version that is, and no others.
// (Not upstream's: wintunnel/notices_test.go does the same for the Windows part.)
func TestNotices(t *testing.T) {
	b, err := os.ReadFile("../../VPNSyncTunnel-LICENSES.txt")
	if err != nil {
		t.Fatal(err)
	}
	all := string(b)
	out, err := exec.Command("go", "env", "GOROOT", "GOVERSION").Output()
	if err != nil {
		t.Fatal(err)
	}
	env := strings.Split(strings.TrimSpace(string(out)), "\n")
	want := map[string]string{
		"Go's standard library " + strings.TrimPrefix(env[1], "go"): env[0],
		"WireGuardKit (wireguard-apple 2fec12a6)":                   "../..",
	}
	for _, goos := range []string{"darwin", "ios"} {
		c := exec.Command("go", "list", "-deps", "-f", "{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}}\t{{.Dir}}{{end}}{{end}}", ".")
		c.Env = append(os.Environ(), "GOOS="+goos, "GOARCH=arm64", "CGO_ENABLED=1")
		out, err := c.Output()
		if err != nil {
			t.Fatal(err)
		}
		for _, l := range strings.Split(string(out), "\n") {
			if name, dir, ok := strings.Cut(l, "\t"); ok {
				want[name] = dir
			}
		}
	}
	if len(want) < 5 {
		t.Fatalf("what is compiled into it isn't known: %v", want)
	}
	line := strings.Repeat("-", 80)
	head, texts, _ := strings.Cut(all, "\n"+line+"\n")
	var listed []string
	for _, l := range strings.Split(head, "\n") {
		if name, ok := strings.CutPrefix(l, "  "); ok {
			listed = append(listed, name[:strings.LastIndex(name, " (")])
		}
	}
	for _, l := range listed {
		if _, ok := want[l]; !ok {
			t.Errorf("%s isn't compiled into it", l)
		}
	}
	for name, dir := range want {
		if !slices.Contains(listed, name) {
			t.Errorf("%s isn't among them", name)
		}
		var text string
		// (Go's own is one folder up when Homebrew installed it)
		for _, f := range []string{"LICENSE", "COPYING", "../LICENSE"} {
			if b, err := os.ReadFile(filepath.Join(dir, f)); err == nil {
				text = strings.Trim(string(b), "\n")
				break
			}
		}
		if text == "" {
			t.Errorf("%s: its licence isn't found in %s", name, dir)
		} else if !strings.Contains(texts, name+"\n"+line+"\n\n"+text+"\n") {
			t.Errorf("%s: the text of its licence is missing or another", name)
		}
	}
}

// The same wireguard-go as the one in "Use This Mac" (homegate/): one version to look after.
func TestSameWireGuard(t *testing.T) {
	version := func(file string) string {
		b, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		for _, l := range strings.Split(string(b), "\n") {
			if f := strings.Fields(l); len(f) >= 2 && f[0] == "golang.zx2c4.com/wireguard" {
				return f[1]
			}
		}
		t.Fatalf("%s has no wireguard-go", file)
		return ""
	}
	if a, b := version("go.mod"), version("../../../../homegate/go.mod"); a != b {
		t.Errorf("wireguard-go is %s here and %s in homegate", a, b)
	}
}
