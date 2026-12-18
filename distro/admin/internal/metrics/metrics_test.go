// SPDX-License-Identifier: MPL-2.0

package metrics

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func write(t *testing.T, dir, name, body string) {
	t.Helper()
	p := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

func state(t *testing.T, dir string, busy, idle, rx, tx, rd, wr string) {
	write(t, dir, "stat", "cpu  "+busy+" 0 0 "+idle+" 0 0 0 0 0 0\ncpu0 1 2 3 4\n")
	write(t, dir, "meminfo", "MemTotal:       16000000 kB\nMemFree: 1 kB\nMemAvailable:   12000000 kB\n")
	write(t, dir, "net/dev", "Inter-|   Receive\n face |bytes\n    lo: 999 0 0 0 0 0 0 0 999 0 0 0 0 0 0 0\n  eth0: "+rx+" 0 0 0 0 0 0 0 "+tx+" 0 0 0 0 0 0 0\n")
	write(t, dir, "diskstats", "   8       0 sda 1 0 "+rd+" 0 1 0 "+wr+" 0 0 0 0\n   8       1 sda1 1 0 999999 0 1 0 999999 0 0 0 0\n   9       0 md0 1 0 999999 0 1 0 999999 0 0 0 0\n 259       0 nvme0n1 1 0 0 0 1 0 0 0 0 0 0\n 259       1 nvme0n1p1 1 0 999999 0 1 0 999999 0 0 0 0\n")
}

func TestRates(t *testing.T) {
	dir := t.TempDir()
	s := &Sampler{Proc: dir, Keep: 2}
	t0 := time.Unix(1000, 0)
	state(t, dir, "100", "900", "1000", "500", "0", "0")
	s.Sample(t0)
	if len(s.Points()) != 0 {
		t.Fatal("the first reading is only a baseline")
	}
	state(t, dir, "350", "1650", "21000", "10500", "200", "400")
	s.Sample(t0.Add(10 * time.Second))
	p := s.Points()[0]
	if p.CPU != 0.25 {
		t.Errorf("cpu = %v", p.CPU)
	}
	if p.NetRx != 2000 || p.NetTx != 1000 {
		t.Errorf("net = %v/%v (loopback must not count)", p.NetRx, p.NetTx)
	}
	if p.DiskRead != 200*512/10 || p.DiskWrite != 400*512/10 {
		t.Errorf("disk = %v/%v (partitions and md must not count)", p.DiskRead, p.DiskWrite)
	}
	if p.MemTotal != 16000000*1024 || p.MemUsed != 4000000*1024 {
		t.Errorf("mem = %v/%v", p.MemUsed, p.MemTotal)
	}
	for i := 2; i < 6; i++ {
		s.Sample(t0.Add(time.Duration(i) * 10 * time.Second))
	}
	if n := len(s.Points()); n != 2 {
		t.Fatalf("kept %d points, want 2", n)
	}
}

func TestWholeDisk(t *testing.T) {
	for name, want := range map[string]bool{
		"sda": true, "sdb1": false, "vda": true, "nvme0n1": true, "nvme0n1p2": false,
		"mmcblk0": true, "mmcblk0p1": false, "md0": false, "dm-0": false, "loop0": false,
	} {
		if wholeDisk(name) != want {
			t.Errorf("wholeDisk(%q) != %v", name, want)
		}
	}
}
