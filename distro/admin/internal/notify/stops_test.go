// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const panicLog = `Panic#1 Part1
<4>[  120.000001] usb 1-1: a device of somebody
<1>[  121.408211][ T1423] BUG: kernel NULL pointer dereference, address: 0000000000000000
<4>[  121.408300][ T1423] RIP: 0010:sysrq_handle_crash+0x16/0x20
<0>[  121.500000][ T1423] Kernel panic - not syncing: Fatal exception
<0>[  121.500001][ T1423] Kernel Offset: disabled
`

func TestStops(t *testing.T) {
	root := t.TempDir()
	put := func(p, text string) {
		t.Helper()
		p = filepath.Join(root, p)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	s := Stops{Root: root, Dir: filepath.Join(root, "var/lib/alpha/notify")}
	start := func(boot, code string) Notice {
		t.Helper()
		put("proc/sys/kernel/random/boot_id", boot+"\n")
		n, ok, err := s.Started()
		if err != nil || ok != (code != "") || n.Code != code {
			t.Fatalf("%s: %+v %v %v, want %q", boot, n, ok, err, code)
		}
		return n
	}
	stop := func() {
		t.Helper()
		if err := s.Stopped(); err != nil {
			t.Fatal(err)
		}
	}

	start("first", "")
	start("first", "") // the service alone was restarted
	stop()
	start("in order", "")
	start("the power was out", CodeStoppedHard)
	stop()

	// The kernel goes on after an oops.
	put("var/lib/systemd/pstore/100/dmesg.txt", strings.Replace(panicLog, panicLine, "", 1))
	start("after an oops", "")

	put("var/lib/systemd/pstore/200/001/dmesg.txt", panicLog)
	n := start("after a panic", CodeCrashed)
	if want := "BUG: kernel NULL pointer dereference, address: 0000000000000000; RIP: 0010:sysrq_handle_crash+0x16/0x20; Fatal exception"; n.Params["reason"] != want {
		t.Fatalf("reason %q", n.Params["reason"])
	}
	stop()
	start("told once", "")

	// A new version that panics early never comes this far: the last run of
	// the old one had ended in order.
	stop()
	put("var/lib/systemd/pstore/300/dmesg.txt", "<0>[    1.2] Kernel panic - not syncing: VFS: Unable to mount root fs on unknown-block(0,0)\n")
	if n := start("the old version again", CodeCrashed); !strings.HasPrefix(n.Params["reason"], "VFS: ") {
		t.Fatal(n.Params)
	}

	put("sys/class/watchdog/watchdog0/bootstatus", "32\n")
	if n := start("after a hang", CodeCrashed); n.Params["reason"] != hung {
		t.Fatal(n.Params)
	}
	put("sys/class/watchdog/watchdog0/bootstatus", "0\n")

	put("run/kinolune-var-restored", "")
	start("/var of a running system came back", "")
}
