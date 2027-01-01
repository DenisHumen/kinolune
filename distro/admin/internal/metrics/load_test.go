// SPDX-License-Identifier: MPL-2.0

package metrics

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// machine is a fake computer of four cores.
type machine struct {
	t              *testing.T
	cg, proc, sysd string
}

func newMachine(t *testing.T) machine {
	d := t.TempDir()
	m := machine{t, filepath.Join(d, "cg"), filepath.Join(d, "proc"), filepath.Join(d, "sys")}
	write(t, m.sysd, "class/hwmon/hwmon0/name", "nvme\n")
	write(t, m.sysd, "class/hwmon/hwmon0/temp1_input", "70000\n")
	write(t, m.sysd, "class/hwmon/hwmon1/name", "coretemp\n")
	write(t, m.sysd, "class/hwmon/hwmon1/temp1_input", "48500\n")
	return m
}

func (m machine) load(file string) *Load {
	return &Load{Cgroup: m.cg, Proc: m.proc, Sys: m.sysd, File: file}
}

// cpu in ticks (100 a second and core) since the start.
func (m machine) cpu(busy, idle int) {
	write(m.t, m.proc, "stat", fmt.Sprintf("cpu  %d 0 0 %d 0 0 0 0 0 0\ncpu0 1 0 0 1\ncpu1 1 0 0 1\ncpu2 1 0 0 1\ncpu3 1 0 0 1\nintr 5\n", busy, idle))
	write(m.t, m.proc, "meminfo", "MemTotal: 16000000 kB\nMemAvailable: 12000000 kB\n")
}

func (m machine) unit(name string, seconds float64, memory, cache int) {
	d := "system.slice/" + name + "/"
	write(m.t, m.cg, d+"cpu.stat", fmt.Sprintf("usage_usec %d\nuser_usec 1\n", int(seconds*1e6)))
	write(m.t, m.cg, d+"memory.current", fmt.Sprintln(memory))
	write(m.t, m.cg, d+"memory.stat", fmt.Sprintf("anon 1\ninactive_file %d\n", cache))
}

func TestGroups(t *testing.T) {
	for unit, want := range map[string]string{
		"alpha-media.service":                 GroupMedia,
		"smb.service":                         GroupFiles,
		"alpha-admin-files@3-77.service":      GroupFiles,
		"kinolune-app-immich.server.service":  "app:immich",
		"kinolune-app-my-app.db.service":      "app:my-app",
		"kinolune-app-immich-folders.service": "",
		"kinolune-app-immich.target":          "",
		"alpha-admin.service":                 "",
		"sshd.service":                        "",
		"kinolune-app-.service":               "",
		"system-getty.slice":                  "",
	} {
		if got := group(unit); got != want {
			t.Errorf("group(%s) = %q, want %q", unit, got, want)
		}
	}
}

func TestLoad(t *testing.T) {
	m := newMachine(t)
	l := m.load("")
	t0 := time.Unix(60_000, 0)
	m.cpu(1000, 1000)
	m.unit("alpha-media.service", 100, 900e6, 400e6)
	m.unit("kinolune-app-immich.server.service", 50, 300e6, 0)
	l.Sample(t0)
	if len(l.Points()) != 0 {
		t.Fatal("the first reading is only a baseline")
	}
	// A minute of four cores is 24000 ticks; half of it was work.
	m.cpu(13000, 13000)
	m.unit("alpha-media.service", 160, 900e6, 400e6) // one core of four
	m.unit("kinolune-app-immich.server.service", 12, 300e6, 0)
	m.unit("kinolune-app-immich.db.service", 12, 100e6, 0)
	m.unit("sshd.service", 999, 5e6, 0)
	l.Sample(t0.Add(time.Minute))
	p := l.Points()[0]
	near := func(what string, got, want float64) {
		t.Helper()
		if d := got - want; d > 1e-9 || d < -1e-9 {
			t.Errorf("%s = %v, want %v", what, got, want)
		}
	}
	near("media", p.Use[GroupMedia].CPU, 0.25)
	// Both programs of the app count, one started again and one is new.
	near("app", p.Use["app:immich"].CPU, 0.1)
	near("system", p.Use[GroupSystem].CPU, 0.15)
	if u := p.Use[GroupMedia]; u.Memory != 500e6 || u.Cache != 400e6 {
		t.Errorf("media memory = %+v", u)
	}
	if u := p.Use[GroupSystem]; u.Memory != 4000000*1024-900e6 {
		t.Errorf("system memory = %+v", u)
	}
	if len(p.Use) != 3 || p.Temp != 48.5 {
		t.Errorf("point = %+v", p)
	}
}

func TestLoadSurvivesARestart(t *testing.T) {
	m := newMachine(t)
	file := filepath.Join(t.TempDir(), "load.jsonl")
	t0 := time.Unix(1_000_000, 0)
	l := m.load(file)
	n := 0
	step := func(l *Load) {
		n++
		m.cpu(1000*n, 23000*n)
		m.unit("alpha-media.service", float64(n), 500e6, 0)
		l.Sample(t0.Add(time.Duration(n) * time.Minute))
	}
	for range batch + 3 { // one is the baseline, two are not written yet
		step(l)
	}
	l.Save()
	f, err := os.OpenFile(file, os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	fmt.Fprintln(f, `{"t":99999999999,"u":{}}`) // a wrong clock
	fmt.Fprint(f, `{"t":10000`)                 // the power went
	f.Close()

	again := m.load(file)
	again.read(t0.Add(time.Duration(n) * time.Minute))
	a, _ := json.Marshal(l.Points())
	b, _ := json.Marshal(again.Points())
	if len(l.Points()) != batch+2 || string(a) != string(b) {
		t.Fatalf("kept %s\nread %s", a, b)
	}
	// A day later nothing of it is left.
	late := m.load(file)
	late.read(t0.Add(25 * time.Hour))
	if len(late.Points()) != 0 {
		t.Errorf("an old day is read: %v", late.Points())
	}
	// A cut line does not spoil the one written after it.
	step(again)
	for range batch {
		step(again)
	}
	third := m.load(file)
	third.read(t0.Add(time.Duration(n) * time.Minute))
	if got, want := len(third.Points()), len(again.Points()); got != want {
		t.Errorf("after the cut line: read %d points, want %d", got, want)
	}
}

func TestTheFileDoesNotGrow(t *testing.T) {
	m := newMachine(t)
	file := filepath.Join(t.TempDir(), "load.jsonl")
	l := m.load(file)
	l.Keep = 10 * time.Minute
	t0 := time.Unix(1_000_000, 0)
	for n := 1; n < 200; n++ {
		m.cpu(1000*n, 23000*n)
		l.Sample(t0.Add(time.Duration(n) * time.Minute))
	}
	if n := len(l.Points()); n != 10 {
		t.Errorf("%d points in memory, want 10", n)
	}
	files, _ := filepath.Glob(file + "*")
	var size int64
	for _, f := range files {
		i, _ := os.Stat(f)
		size += i.Size()
	}
	if len(files) != 2 || size > 40*100 {
		t.Errorf("files %v, %d bytes", files, size)
	}
	again := m.load(file)
	again.Keep = l.Keep
	again.read(t0.Add(199 * time.Minute))
	if n := len(again.Points()); n < 5 {
		t.Errorf("read %d points over two files", n)
	}
}

func TestDay(t *testing.T) {
	l := &Load{}
	use := func(media, app float64) map[string]Use {
		u := map[string]Use{GroupSystem: {CPU: 0.1, Memory: 100}, GroupMedia: {CPU: media, Memory: uint64(media * 1000)}}
		if app > 0 {
			u["app:a"] = Use{CPU: app, Memory: 700}
		}
		return u
	}
	l.Seed([]LoadPoint{
		{T: 600, Temp: 40, Use: use(0.2, 0)},
		{T: 660, Temp: 55, Use: use(0.4, 0.2)},
		{T: 3000, Temp: 41, Use: use(0.5, 0.4)}, // the server was off in between
	})
	d := l.Day(5 * time.Minute)
	if fmt.Sprint(d.Times, d.Temperatures, d.Temperature) != "[600 3000] [55 41] 41" {
		t.Errorf("times %v temperatures %v now %v", d.Times, d.Temperatures, d.Temperature)
	}
	if len(d.Groups) != 3 || d.Groups[0].ID != "app:a" || d.Groups[1].ID != GroupMedia || d.Groups[2].ID != GroupSystem {
		t.Fatalf("groups = %+v", d.Groups)
	}
	a, media := d.Groups[0], d.Groups[1]
	if *a.CPUs[0] != 0.1 || *a.CPUs[1] != 0.4 || *a.Memories[0] != 700 {
		t.Errorf("app = %v %v", *a.CPUs[0], *a.CPUs[1])
	}
	if *media.CPUs[0] != 0.3 || *media.Memories[0] != 400 || media.MemoryTop != 500 || media.CPU != 0.5 {
		t.Errorf("media = %+v", media)
	}
	b, _ := json.Marshal((&Load{}).Day(time.Minute))
	if string(b) != `{"step":60,"times":[],"temperature":0,"temperatures":[],"groups":[]}` {
		t.Errorf("empty day = %s", b)
	}
}
