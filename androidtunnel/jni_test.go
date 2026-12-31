package main

import (
	"crypto/ecdh"
	"encoding/hex"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"golang.org/x/sys/unix"
	"vpnsync/androidtunnel/core"
)

// The library as Java sees it, with a Java of this computer in Android's place: jni.c, the callback, and who may be asked
// on which thread. Needs JAVA_HOME (a JDK), or Homebrew's openjdk@21.
func TestFromJava(t *testing.T) {
	home := os.Getenv("JAVA_HOME")
	if home == "" {
		home = "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
	}
	if _, err := os.Stat(filepath.Join(home, "include", "jni.h")); err != nil {
		if os.Getenv("CI") != "" {
			t.Fatal("no JDK in JAVA_HOME")
		}
		t.Skip("no JDK: set JAVA_HOME")
	}
	tmp := t.TempDir()
	run := func(env []string, name string, args ...string) {
		t.Helper()
		c := exec.Command(name, args...)
		c.Env = append(os.Environ(), env...)
		if out, err := c.CombinedOutput(); err != nil {
			t.Fatalf("%s: %v\n%s", name, err, out)
		}
	}
	lib := filepath.Join(tmp, "libtrial.so")
	inc := filepath.Join(home, "include")
	run([]string{"CGO_ENABLED=1", fmt.Sprintf("CGO_CFLAGS=-Wall -Wextra -Werror -I%s -I%s", inc, filepath.Join(inc, runtime.GOOS))},
		"go", "build", "-tags", "jnitrial", "-buildmode=c-shared", "-o", lib, ".")
	src, _ := filepath.Glob("testdata/java/local/vpnsync/link/*.java")
	run(nil, filepath.Join(home, "bin", "javac"), append([]string{"-d", tmp}, src...)...)

	trial := func(tuns int, class string, args ...string) ([]byte, error) {
		java := exec.Command(filepath.Join(home, "bin", "java"), append([]string{"-Xcheck:jni", "-cp", tmp, "local.vpnsync.link." + class}, args...)...)
		for i := range tuns {
			java.ExtraFiles = append(java.ExtraFiles, os.NewFile(uintptr(aTun(t)), "tun"))
			java.Args = append(java.Args, fmt.Sprint(3+i))
		}
		for _, f := range java.ExtraFiles {
			unix.CloseOnExec(int(f.Fd()))
		}
		defer func() {
			for _, f := range java.ExtraFiles {
				f.Close()
			}
		}()
		return java.CombinedOutput()
	}

	for _, kind := range []core.Kind{core.WireGuard, core.AmneziaWG} {
		// the server has the key 1, the phone the key 2
		public := func(n int) string {
			b := make([]byte, 32)
			b[31] = byte(n)
			k, err := ecdh.X25519().NewPrivateKey(b)
			if err != nil {
				t.Fatal(err)
			}
			return hex.EncodeToString(k.PublicKey().Bytes())
		}
		c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		port := c.LocalAddr().(*net.UDPAddr).Port
		c.Close()
		disguise := ""
		if kind == core.AmneziaWG {
			b, err := os.ReadFile("testdata/amneziawg/stronger.uapi")
			if err != nil {
				t.Fatal(err)
			}
			disguise = string(b)
		}
		one := func(me, other, listen, port int) string {
			s := fmt.Sprintf("private_key=%064x\n%s", me, disguise)
			if listen != 0 {
				s += fmt.Sprintf("listen_port=%d\n", listen)
			}
			return s + fmt.Sprintf("public_key=%s\nallowed_ip=0.0.0.0/0\nendpoint=127.0.0.1:%d\npersistent_keepalive_interval=25\n", public(other), port)
		}
		// (the phone's port is fixed too: core's server doesn't follow a phone to another one)
		p, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		phonePort := p.LocalAddr().(*net.UDPAddr).Port
		p.Close()
		server, err := core.Start(kind, aTun(t), one(1, 2, port, phonePort), nil)
		if err != nil {
			t.Fatal(err)
		}
		file := filepath.Join(tmp, "settings")
		if err := os.WriteFile(file, []byte(one(2, 1, phonePort, port)), 0o600); err != nil {
			t.Fatal(err)
		}
		out, err := trial(40, "Trial", lib, file, fmt.Sprint(kind))
		server.Close()
		if err != nil || !strings.Contains(string(out), "ALL WELL") || strings.Contains(string(out), "WARNING in native method") {
			t.Errorf("kind %d: %v\n%s", kind, err, out)
		}
		t.Logf("kind %d: %s", kind, out)
	}

	// Xray, with a server that takes connections and says nothing
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	file := filepath.Join(tmp, "xray")
	if err := os.WriteFile(file, fmt.Appendf(nil, `{"inbounds":[{"tag":"tun","protocol":"tun","settings":{"name":"tun0","mtu":1500}}],
 "outbounds":[{"protocol":"shadowsocks","settings":{"address":"127.0.0.1","port":%d,"method":"2022-blake3-aes-128-gcm",
  "password":"AAAAAAAAAAAAAAAAAAAAAA==:AQEBAQEBAQEBAQEBAQEBAQ=="}}]}`, l.Addr().(*net.TCPAddr).Port), 0o600); err != nil {
		t.Fatal(err)
	}
	out, err := trial(14, "XrayTrial", lib, file)
	if err != nil || !strings.Contains(string(out), "ALL WELL") || strings.Contains(string(out), "WARNING in native method") {
		t.Errorf("Xray: %v\n%s", err, out)
	}
	t.Logf("Xray: %s", out)
}
