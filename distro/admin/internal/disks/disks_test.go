// SPDX-License-Identifier: MPL-2.0

package disks

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestNames(t *testing.T) {
	n := Of([]string{"/dev/disk/by-path/pci-0000:00:1f.2-ata-3.0", "/dev/disk/by-path/pci-0000:00:1f.2-ata-3", "/dev/disk/by-id/ata-WDC_WD40-1_X", "/dev/disk/by-id/wwn-0x5001-part1",
		"/dev/disk/by-id/wwn-0x5000", "/dev/disk/by-uuid/abc"})
	if n.Port != "by-path/pci-0000:00:1f.2-ata-3" || n.ID != "by-id/wwn-0x5000" {
		t.Errorf("%+v", n)
	}
	if n := Of([]string{"/dev/disk/by-path/pci-0000:00:14.0-usb-0:1:1.0-scsi-0:0:0:0", "/dev/disk/by-id/usb-Stick-0:0"}); n.Port != "" || n.ID != "by-id/usb-Stick-0:0" {
		t.Errorf("a stick: %+v", n)
	}
	dir := t.TempDir()
	dev := filepath.Join(dir, "sda")
	_ = os.WriteFile(dev, nil, 0o600)
	_ = os.MkdirAll(dir+"/by-path", 0o700)
	_ = os.Symlink("../sda", dir+"/by-path/pci-1")
	_ = os.Symlink("../sdb", dir+"/by-path/pci-2")
	real, _ := filepath.EvalSymlinks(dev)
	if n := Look(dir, real); n.Port != "by-path/pci-1" || n.ID != "" {
		t.Errorf("%+v", n)
	}
}

// A number belongs to one bay, and stays with it when another disk comes.
func TestBays(t *testing.T) {
	s, err := Load(filepath.Join(t.TempDir(), "none.json"))
	if err != nil {
		t.Fatal(err)
	}
	s.SetBay("a", 1)
	s.SetBay("b", 2)
	s.SetBay("b", 1)
	if len(s.Bays) != 1 || s.Bays["b"] != 1 {
		t.Errorf("%v", s.Bays)
	}
	s.SetBay("b", 0)
	s.SetSpare("x", true)
	s.SetSpare("x", true)
	if len(s.Bays) != 0 || !slices.Equal(s.Spares, []string{"x"}) {
		t.Errorf("%+v", s)
	}
}

// What smartctl 7.5 says, cut down.
const (
	ataRuns = `{"ata_smart_data":{"self_test":{"status":{"value":%d,"string":"%s","remaining_percent":%d},"polling_minutes":{"short":2,"extended":400}},"capabilities":{"self_tests_supported":true}}}`
	ataDone = `{"ata_smart_data":{"self_test":{"status":{"value":%d,"string":"%s"},"polling_minutes":{"short":2,"extended":400}},"capabilities":{"self_tests_supported":true}}}`
	nvme    = `{"nvme_optional_admin_commands":{"self_test":true},"nvme_self_test_log":{"current_self_test_operation":{"value":%d},"current_self_test_completion_percent":%d,"table":[{"self_test_result":{"value":%d,"string":"%s"}}]}}`
)

func TestAsk(t *testing.T) {
	for _, x := range []struct {
		out  string
		want Check
	}{
		{fmt.Sprintf(ataRuns, 249, "in progress, 90% remaining", 90), Check{Can: true, Running: true, Done: 0.1, Minutes: 400}},
		{fmt.Sprintf(ataDone, 0, "completed without error"), Check{Can: true, Minutes: 400}},
		{fmt.Sprintf(ataDone, 25, "was aborted by the host"), Check{Can: true, Minutes: 400}},
		{"warning: odd\n" + fmt.Sprintf(ataDone, 121, "read failure"), Check{Can: true, Bad: true, Words: "read failure", Minutes: 400}},
		{fmt.Sprintf(nvme, 2, 50, 0, ""), Check{Can: true, Running: true, Done: 0.5}},
		{fmt.Sprintf(nvme, 0, 0, 7, "Completed: failed segments"), Check{Can: true, Bad: true, Words: "Completed: failed segments"}},
		{`{"device":{"type":"scsi"}}`, Check{}},
	} {
		c, err := Ask(t.Context(), &disk{says: []string{x.out}}, "/dev/x")
		c.Done = float64(int(c.Done*100+0.5)) / 100
		if err != nil || c != x.want {
			t.Errorf("%s:\n%+v %v", x.out, c, err)
		}
	}
	if _, err := Ask(t.Context(), &disk{says: []string{"no such device"}}, "/dev/x"); err == nil {
		t.Error("no answer is no answer")
	}
}

// disk answers one thing after another, the last one for ever.
type disk struct {
	says  []string
	calls []string
}

func (d *disk) Run(_ context.Context, _ string, name string, args ...string) (string, error) {
	d.calls = append(d.calls, strings.Join(args, " "))
	if args[0] != "-j" {
		return "", nil
	}
	out := d.says[0]
	if len(d.says) > 1 {
		d.says = d.says[1:]
	}
	return out, errors.New("exit status 64") // an old entry in its log
}

func TestRunCheck(t *testing.T) {
	idle, runs, bad := fmt.Sprintf(ataDone, 0, ""), fmt.Sprintf(ataRuns, 244, "", 40), fmt.Sprintf(ataDone, 112, "read failure")
	var far float64
	check := func(d *disk, ctx context.Context) error {
		far = -1
		return RunCheck(ctx, d, "/dev/x", true, time.Millisecond, func(p float64) { far = p })
	}
	d := &disk{says: []string{idle, idle, runs, runs, idle}}
	if err := check(d, t.Context()); err != nil || far != 0.6 || !slices.Contains(d.calls, "-t long /dev/x") {
		t.Error(err, far, d.calls)
	}
	// One that runs already is joined, not begun anew.
	d = &disk{says: []string{runs, runs, bad}}
	if err := check(d, t.Context()); !errors.Is(err, ErrBad) || slices.Contains(d.calls, "-t long /dev/x") {
		t.Error(err, d.calls)
	}
	if err := check(&disk{says: []string{"{}"}}, t.Context()); !errors.Is(err, ErrNoCheck) {
		t.Error(err)
	}
	d = &disk{says: []string{idle, runs}}
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
	defer cancel()
	if err := check(d, ctx); err == nil || d.calls[len(d.calls)-1] != "-X /dev/x" {
		t.Error("the disk was not told to stop:", err, d.calls)
	}
}

func TestZero(t *testing.T) {
	at := filepath.Join(t.TempDir(), "disk")
	if err := os.WriteFile(at, []byte(strings.Repeat("secret! ", (2*piece+4096)/8)), 0o600); err != nil {
		t.Fatal(err)
	}
	var far float64
	if err := Zero(t.Context(), at, func(p float64) { far = p }); err != nil || far != 1 {
		t.Fatal(err, far)
	}
	b, _ := os.ReadFile(at)
	if len(b) != 2*piece+4096 || strings.Trim(string(b), "\x00") != "" {
		t.Error("something is left", len(b))
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err := Zero(ctx, at, nil); !errors.Is(err, context.Canceled) {
		t.Error(err)
	}
}

func TestBlink(t *testing.T) {
	sys, dir := t.TempDir(), t.TempDir()
	dev := filepath.Join(dir, "sdq")
	_ = os.WriteFile(dev, make([]byte, 1<<20), 0o600)
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Millisecond)
	defer cancel()
	if err := Blink(ctx, sys, dev); err != nil { // no lamp of its own
		t.Error(err)
	}
	slot := filepath.Join(sys, "class/enclosure/0:0:0:0/Slot 03")
	_ = os.MkdirAll(slot+"/device/block/sdq", 0o700)
	_ = os.WriteFile(slot+"/locate", []byte("0"), 0o600)
	ctx, stop := context.WithCancel(t.Context())
	done := make(chan error)
	go func() { done <- Blink(ctx, sys, dev) }()
	lamp := func(want string) {
		for end := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
			if b, _ := os.ReadFile(slot + "/locate"); string(b) == want {
				return
			} else if time.Now().After(end) {
				t.Fatalf("the lamp: %q, not %s", b, want)
			}
		}
	}
	lamp("1")
	stop()
	if err := <-done; err != nil {
		t.Error(err)
	}
	lamp("0")
}

// TestZeroOnRealDisk: distro/admin/tests/spare-container.sh runs it.
func TestZeroOnRealDisk(t *testing.T) {
	dev := os.Getenv("ALPHA_ZERO_TEST")
	if dev == "" {
		t.Skip("ALPHA_ZERO_TEST is not set")
	}
	if err := Zero(t.Context(), dev, func(float64) {}); err != nil {
		t.Fatal(err)
	}
}
