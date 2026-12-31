package main

import (
	"encoding/json"
	"errors"
	"io"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

// What may be in the library. (MPL-2.0 for Xray and OpenVPN: its notice says where the source is.)
var allowed = []string{"MIT", "BSD-2-Clause", "BSD-3-Clause", "Apache-2.0", "ISC", "MPL-2.0"}

// Not a module: what jni.c and android.go are modelled on.
const modelled = "WireGuard for Android's libwg-go e7b3a3c118836e112620b1302a8ba1873ad4daac"

// licenceOf says which licence a text is, "" for one that isn't known here. A text with several in it is all of them, as
// "Apache-2.0, MIT".
func licenceOf(text string) string {
	text = strings.Join(strings.Fields(text), " ")
	has := func(s string) bool { return strings.Contains(text, s) }
	switch {
	case has("Mozilla Public License Version 2.0"): // (first: it speaks of the GPL)
		return "MPL-2.0"
	case regexp.MustCompile(`(?i)general public licen[sc]e`).MatchString(text):
		return "GPL"
	}
	var all []string
	if has("Apache License Version 2.0") {
		all = append(all, "Apache-2.0")
	}
	if has("Redistribution and use in source and binary forms") {
		if regexp.MustCompile(`(?i)neither the name`).MatchString(text) {
			all = append(all, "BSD-3-Clause")
		} else {
			all = append(all, "BSD-2-Clause")
		}
	}
	if has("Permission to use, copy, modify, and/or distribute this software for any purpose") || has("Permission to use, copy, modify, and distribute this software for any purpose") {
		all = append(all, "ISC")
	}
	if has("Permission is hereby granted, free of charge, to any person") {
		all = append(all, "MIT")
	}
	return strings.Join(all, ", ")
}

type pkg struct {
	ImportPath, Dir string
	Standard        bool
	Module          *struct {
		Path, Version, Dir string
		Main               bool
		Replace            *struct{ Path, Version string }
	}
	GoFiles, CgoFiles, CFiles, HFiles, SFiles []string
}

// compiled is every package that is in the library, for one kind of processor or another.
func compiled(t *testing.T) (all []pkg) {
	for _, arch := range []string{"arm64", "arm", "amd64"} {
		c := exec.Command("go", "list", "-deps", "-json", ".")
		c.Env = append(os.Environ(), "GOOS=android", "GOARCH="+arch, "CGO_ENABLED=1")
		out, err := c.Output()
		if err != nil {
			t.Fatal(err)
		}
		d := json.NewDecoder(strings.NewReader(string(out)))
		for {
			var p pkg
			if err := d.Decode(&p); errors.Is(err, io.EOF) {
				break
			} else if err != nil {
				t.Fatal(err)
			}
			all = append(all, p)
		}
	}
	return all
}

// further is which other licences a module has for a package of its own, or for a part of it: in the package's folder and
// in those above it. (PATENTS, beside Go's own licence, gives more than that and asks for nothing.)
func further(t *testing.T, dir, module string) (all []string) {
	for ; ; dir = filepath.Dir(dir) {
		files, err := os.ReadDir(dir)
		if err != nil {
			t.Fatal(err)
		}
		for _, f := range files {
			of := regexp.MustCompile(`(?i)^(licen[sc]e|copying|unlicense|notice)`).MatchString(f.Name())
			if of && !f.IsDir() && (dir != module || !regexp.MustCompile(`^(LICENSE|COPYING)(\.(txt|md))?$`).MatchString(f.Name())) {
				rel, _ := filepath.Rel(module, filepath.Join(dir, f.Name()))
				all = append(all, filepath.ToSlash(rel))
			}
		}
		if dir == module || len(dir) <= len(module) {
			return all
		}
	}
}

// licenceOfFile is licenceOf for a module's folder.
func licenceOfFile(dir string) string {
	b, _ := os.ReadFile(filepath.Join(dir, "LICENSE"))
	return licenceOf(string(b))
}

// source is what names a version in its repository on GitHub: a tag, or as much of the commit as Go puts in a version
// without one.
func source(version string) string {
	if at := strings.LastIndex(version, "-"); at > 0 {
		return version[at+1:]
	}
	return "/tree/" + version
}

// LICENSES.txt, which goes with the apps, has the licences of what is compiled into the library, each in the version that
// is, and no others; and none that the apps couldn't be passed on with.
func TestNotices(t *testing.T) {
	b, err := os.ReadFile("LICENSES.txt")
	if err != nil {
		t.Fatal(err)
	}
	root, err := exec.Command("go", "env", "GOROOT", "GOVERSION").Output()
	if err != nil {
		t.Fatal(err)
	}
	env := strings.Split(strings.TrimSpace(string(root)), "\n")
	want := map[string]string{"Go's standard library " + strings.TrimPrefix(env[1], "go"): env[0], modelled: ""}
	packages := compiled(t)
	seen := map[string]bool{}
	for _, p := range packages {
		if p.Standard || seen[p.ImportPath] {
			continue
		}
		seen[p.ImportPath] = true
		switch m := p.Module; {
		case m.Main:
		case m.Replace != nil: // (our own in place of another's: it's under our licence, and only a folder of ours can be)
			if m.Path != "github.com/juju/ratelimit" || m.Replace.Path != "./ratelimit" || m.Replace.Version != "" {
				t.Errorf("%s is %+v", m.Path, *m.Replace)
			}
		default:
			want[m.Path+" "+m.Version] = m.Dir
			for _, f := range further(t, p.Dir, m.Dir) {
				want[m.Path+" "+m.Version+", "+f] = filepath.Join(m.Dir, f)
			}
		}
		// a file can be under another licence than its module
		for _, f := range slices.Concat(p.GoFiles, p.CgoFiles, p.CFiles, p.HFiles, p.SFiles) {
			b, err := os.ReadFile(filepath.Join(p.Dir, f))
			if err != nil {
				t.Fatal(err)
			}
			if m := regexp.MustCompile(`(?i)\b[AL]?GPL|general public licen[sc]e`).Find(b); m != nil {
				t.Errorf("%s/%s speaks of %q: is it under that?", p.ImportPath, f, m)
			}
		}
	}
	if len(want) < 6 {
		t.Fatalf("what is compiled into it isn't known: %v", want)
	}

	line := "\n" + strings.Repeat("-", 80) + "\n"
	head, texts, _ := strings.Cut(string(b), line)
	// under MPL-2.0 there's more to say: where the source is, of this very version
	for _, name := range slices.Sorted(maps.Keys(want)) {
		if _, version, _ := strings.Cut(name, " "); licenceOfFile(want[name]) == "MPL-2.0" && !strings.Contains(head, source(version)) {
			t.Errorf("%s: it doesn't say where its source is (%s)", name, source(version))
		}
	}
	listed := map[string]string{}
	for _, l := range strings.Split(head, "\n") {
		if l, ok := strings.CutPrefix(l, "  "); ok && !strings.HasPrefix(l, " ") {
			name, licence, _ := strings.Cut(l, " (")
			listed[name] = strings.TrimSuffix(licence, ")")
		}
	}
	for _, name := range slices.Sorted(maps.Keys(listed)) {
		if _, ok := want[name]; !ok {
			t.Errorf("%s isn't compiled into it", name)
		}
		for _, l := range strings.Split(listed[name], ", ") {
			if !slices.Contains(allowed, l) {
				t.Errorf("%s: %s isn't a licence it may have", name, l)
			}
		}
	}
	for _, name := range slices.Sorted(maps.Keys(want)) {
		if listed[name] == "" {
			t.Errorf("%s isn't among them", name)
		}
		_, text, _ := strings.Cut("\n"+texts, "\n"+name+line+"\n")
		text, _, _ = strings.Cut(text, "\n"+line)
		text = strings.Trim(text, "\n")
		if strings.HasSuffix(name, ", NOTICE.txt") { // (not a licence, but Apache-2.0 has it passed on)
			if listed[name] != "Apache-2.0" {
				t.Errorf("%s: the list says %q", name, listed[name])
			}
		} else if got := licenceOf(text); got != listed[name] || got == "" {
			t.Errorf("%s: its text is %q, and the list says %q", name, got, listed[name])
		}
		if name == modelled {
			continue
		}
		var own string
		// (Go's own is one folder up when Homebrew installed it, and one of the further ones is named itself)
		for _, f := range []string{"", "LICENSE", "LICENSE.txt", "LICENSE.md", "COPYING", "../LICENSE"} {
			if b, err := os.ReadFile(filepath.Join(want[name], f)); err == nil {
				own = strings.Trim(strings.ReplaceAll(string(b), "\r\n", "\n"), "\n")
				break
			}
		}
		if own == "" {
			t.Errorf("%s: its licence isn't found in %s", name, want[name])
		} else if own != text {
			t.Errorf("%s: the text of its licence is missing or another", name)
		}
	}
}

// What the apps' VPN connection has outside the library is named too, at the end: WireGuard for Android's Java code, in
// the version the apps are built with, and what was taken from its GoBackend.java. Both are under Apache-2.0, whose
// text is the one that TestNotices holds the file to for libwg-go.
func TestNoticesOutsideTheLibrary(t *testing.T) {
	read := func(path string) string {
		b, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	version := regexp.MustCompile(`(?m)^wireguard = "([^"]+)"`).FindStringSubmatch(read("../multiplatform/gradle/libs.versions.toml"))
	if version == nil {
		t.Fatal("libs.versions.toml doesn't say which version of WireGuard's library the apps have")
	}
	line := strings.Repeat("-", 80)
	_, section, found := strings.Cut(read("LICENSES.txt"), "\n"+line+"\nIn the apps, outside the library\n"+line+"\n")
	if !found {
		t.Fatal("LICENSES.txt doesn't say what the apps have outside the library")
	}
	for _, want := range []string{
		"\n  com.wireguard.android:tunnel " + version[1] + ", its Java code (Apache-2.0)\n",
		"\n  GoBackend.java, followed by TunnelService.kt and TunSpec.kt (Apache-2.0)\n",
		"\"" + modelled[:strings.LastIndex(modelled, " ")] + "\"",
		"Copyright © 2017-2025 WireGuard LLC",
		"Copyright © 2016 Southern Storm Software",
		"are not included in the apps",
		"changed",
	} {
		if !strings.Contains(section, want) {
			t.Errorf("what is outside the library has to say %q", want)
		}
	}
}

func TestLicenceOf(t *testing.T) {
	for want, text := range map[string]string{
		"GPL":             "GNU LESSER GENERAL PUBLIC\n   LICENSE Version 3",
		"MPL-2.0":         "Mozilla Public License Version 2.0\n ... the GNU General Public License, Version 2.0",
		"ISC":             "Permission to use, copy, modify, and/or distribute this software for any\npurpose with or without fee",
		"":                "All rights reserved.",
		"Apache-2.0, MIT": "Permission is hereby granted, free of charge, to any person\n---\nApache License\nVersion 2.0, January 2004",
	} {
		if got := licenceOf(text); got != want {
			t.Errorf("%q: %q", text, got)
		}
	}
}

// Our own ratelimit is a module of its own, so "go test ./..." leaves its tests out: they are run from here.
func TestRatelimit(t *testing.T) {
	if out, err := exec.Command("go", "test", "github.com/juju/ratelimit").CombinedOutput(); err != nil {
		t.Errorf("%v\n%s", err, out)
	}
}
