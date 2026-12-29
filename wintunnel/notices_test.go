package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
)

// The licences that go with the program are those of what is compiled into it, each in the version that is, and no others.
func TestNotices(t *testing.T) {
	plain := func(b []byte) string { return strings.ReplaceAll(string(b), "\r\n", "\n") }
	all := plain(notices)
	root, err := exec.Command("go", "env", "GOROOT", "GOVERSION").Output()
	if err != nil {
		t.Fatal(err)
	}
	env := strings.Split(strings.TrimSpace(plain(root)), "\n")
	want := map[string]string{"Go's standard library " + strings.TrimPrefix(env[1], "go"): env[0]}
	for _, arch := range []string{"amd64", "arm64"} {
		c := exec.Command("go", "list", "-deps", "-f", "{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}}\t{{.Dir}}{{end}}{{end}}", ".")
		c.Env = append(os.Environ(), "GOOS=windows", "GOARCH="+arch, "CGO_ENABLED=0")
		out, err := c.Output()
		if err != nil {
			t.Fatal(err)
		}
		for _, l := range strings.Split(plain(out), "\n") {
			if name, dir, ok := strings.Cut(l, "\t"); ok {
				want[name] = dir
			}
		}
	}
	if len(want) < 5 {
		t.Fatalf("what is compiled into it isn't known: %v", want)
	}
	head, texts, _ := strings.Cut(all, "\n"+strings.Repeat("-", 80)+"\n")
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
				text = strings.Trim(plain(b), "\n")
				break
			}
		}
		if text == "" {
			t.Errorf("%s: its licence isn't found in %s (%s)", name, dir, runtime.GOOS)
		} else if !strings.Contains(texts, name+"\n"+strings.Repeat("-", 80)+"\n\n"+text+"\n") {
			t.Errorf("%s: the text of its licence is missing or another", name)
		}
	}
}
