// SPDX-License-Identifier: MPL-2.0

package metrics

import (
	"math"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"testing"
	"time"
)

// TestRealLoad compares a sample with systemd-cgtop over the same time; run by
// tests/load-container.sh with systemd and busy services.
func TestRealLoad(t *testing.T) {
	if os.Getenv("ALPHA_LOAD_REAL") == "" {
		t.Skip("needs systemd, see tests/load-container.sh")
	}
	const span = 20 * time.Second
	l := &Load{}
	l.Sample(time.Now())
	out := make(chan string)
	go func() {
		b, _ := exec.Command("systemd-cgtop", "--batch", "--raw", "--iterations=2", "--delay=20s", "--depth=2").Output()
		out <- string(b)
	}()
	time.Sleep(span)
	took := time.Now()
	l.Sample(took)
	took2 := time.Since(took)
	got := l.Points()[0].Use
	cores := float64(read("/proc").cores)
	// The second table is the one with the rates: group, tasks, % of a core, memory.
	cpu, memory := map[string]float64{}, map[string]float64{}
	for line := range strings.Lines(<-out) {
		f := strings.Fields(line)
		if len(f) < 4 || !strings.Contains(f[0], "system.slice/") {
			continue
		}
		unit := f[0][strings.LastIndex(f[0], "/")+1:]
		if v, err := strconv.ParseFloat(f[2], 64); err == nil {
			cpu[unit] = v / 100
		}
		if v, err := strconv.ParseFloat(f[3], 64); err == nil {
			memory[unit] = v
		}
	}
	for g, units := range map[string][]string{
		GroupMedia:   {"alpha-media.service"},
		"app:immich": {"kinolune-app-immich.server.service", "kinolune-app-immich.db.service"},
	} {
		var c, m float64
		for _, u := range units {
			if cpu[u] == 0 {
				t.Errorf("cgtop does not show %s: %v", u, cpu)
			}
			c += cpu[u]
			m += memory[u]
		}
		u := got[g]
		t.Logf("%s: processor %.3f of a core, cgtop %.3f; memory %d, cgtop %.0f", g, u.CPU*cores, c, u.Memory+u.Cache, m)
		if math.Abs(u.CPU*cores-c) > 0.05*c+0.01 {
			t.Errorf("%s: processor %.3f, cgtop %.3f", g, u.CPU*cores, c)
		}
		if u.Memory < 20e6 {
			t.Errorf("%s: memory %d, its programs hold 30 MB each", g, u.Memory)
		}
		if math.Abs(float64(u.Memory+u.Cache)-m) > 0.05*m {
			t.Errorf("%s: memory %d, cgtop %.0f", g, u.Memory+u.Cache, m)
		}
	}
	t.Logf("a sample takes %v", took2)
	if took2 > 100*time.Millisecond {
		t.Errorf("a sample takes %v", took2)
	}
}
