// SPDX-License-Identifier: MPL-2.0

package metrics

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Who the load belongs to (DIST-074). Apps are GroupApp + the id of the app.
const (
	GroupMedia  = "media"  // the media server, with its FFmpeg
	GroupFiles  = "files"  // shared folders and Files in the browser
	GroupSystem = "system" // all the rest: the system itself, the kernel, people's sessions
	GroupApp    = "app:"
)

// group of a unit of system.slice; "" is the rest, which is not read but
// left over.
func group(unit string) string {
	name, ok := strings.CutSuffix(unit, ".service")
	if !ok {
		return ""
	}
	if rest, ok := strings.CutPrefix(name, "kinolune-app-"); ok {
		// kinolune-app-ID.PROGRAM (internal/apps/quadlet.go); an id has no dots.
		id, _, container := strings.Cut(rest, ".")
		if container && id != "" {
			return GroupApp + id
		}
		return ""
	}
	switch name {
	case "alpha-media":
		return GroupMedia
	case "smb", "nmb", "alpha-admin-files":
		return GroupFiles
	}
	if strings.HasPrefix(name, "alpha-admin-files@") {
		return GroupFiles
	}
	return ""
}

// Use is what one group took.
type Use struct {
	CPU    float64 // 0..1 of all cores, on average since the sample before
	Memory uint64  // bytes its programs hold
	Cache  uint64  // bytes of files the system keeps in memory for it and gives up when needed
}

// MarshalJSON keeps a point short: [cpu, memory, cache].
func (u Use) MarshalJSON() ([]byte, error) {
	return json.Marshal([3]float64{math.Round(u.CPU*1e5) / 1e5, float64(u.Memory), float64(u.Cache)})
}

// UnmarshalJSON reads it back.
func (u *Use) UnmarshalJSON(b []byte) error {
	var v [3]float64
	if err := json.Unmarshal(b, &v); err != nil {
		return err
	}
	u.CPU, u.Memory, u.Cache = v[0], uint64(max(v[1], 0)), uint64(max(v[2], 0))
	return nil
}

// LoadPoint is one sample of all groups.
type LoadPoint struct {
	T    int64          `json:"t"` // unix s
	Temp float64        `json:"c,omitempty"`
	Use  map[string]Use `json:"u"`
}

// Load samples the control groups of the services once a minute and keeps a
// day. The numbers of a group are those of systemd-cgtop: the time of the
// processor from cpu.stat, and Memory + Cache = memory.current.
type Load struct {
	Cgroup   string        // default /sys/fs/cgroup
	Proc     string        // default /proc
	Sys      string        // default /sys
	File     string        // where the day is kept over a restart; "" is nowhere
	Interval time.Duration // default a minute
	Keep     time.Duration // default 24 h

	mu      sync.Mutex
	points  []LoadPoint
	usage   map[string]uint64 // µs of a unit at the last sample
	last    *raw
	unsaved []LoadPoint
	inFile  int
	torn    bool // the file may end in the middle of a line
}

// batch: so many samples are written at once, the system disk is not woken
// every minute for a line.
const batch = 5

func or(s, def string) string {
	if s == "" {
		return def
	}
	return s
}

func (l *Load) interval() time.Duration {
	if l.Interval <= 0 {
		return time.Minute
	}
	return l.Interval
}

func (l *Load) keep() time.Duration {
	if l.Keep <= 0 {
		return 24 * time.Hour
	}
	return l.Keep
}

// Run reads what is kept and samples until ctx ends.
func (l *Load) Run(ctx context.Context) {
	l.read(time.Now())
	l.Sample(time.Now())
	t := time.NewTicker(l.interval())
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			l.Save()
			return
		case now := <-t.C:
			l.Sample(now)
		}
	}
}

// Sample takes one reading; the first one only sets the baseline.
func (l *Load) Sample(now time.Time) {
	r := read(or(l.Proc, "/proc"))
	r.at = now
	dir := filepath.Join(or(l.Cgroup, "/sys/fs/cgroup"), "system.slice")
	entries, _ := os.ReadDir(dir)

	l.mu.Lock()
	defer l.mu.Unlock()
	usage := map[string]uint64{}
	spent := map[string]uint64{}
	use := map[string]Use{}
	for _, e := range entries {
		g := group(e.Name())
		if g == "" || !e.IsDir() {
			continue
		}
		unit := filepath.Join(dir, e.Name())
		at := keyed(filepath.Join(unit, "cpu.stat"))["usage_usec"]
		usage[e.Name()] = at
		if before, known := l.usage[e.Name()]; known && before <= at {
			spent[g] += at - before
		} else {
			spent[g] += at // it started, or started again, since the last sample
		}
		u := use[g]
		all := single(filepath.Join(unit, "memory.current"))
		cache := min(keyed(filepath.Join(unit, "memory.stat"))["inactive_file"], all)
		u.Memory += all - cache
		u.Cache += cache
		use[g] = u
	}
	p := l.last
	l.usage, l.last = usage, &r
	if p == nil || sub(r.cpuAll, p.cpuAll) == 0 || !now.After(p.at) {
		return
	}
	busy := float64(sub(r.cpuBusy, p.cpuBusy)) / float64(sub(r.cpuAll, p.cpuAll))
	room := now.Sub(p.at).Seconds() * 1e6 * float64(max(r.cores, 1))
	rest := Use{CPU: busy, Memory: r.memUsed}
	for g, u := range use {
		u.CPU = min(float64(spent[g])/room, 1)
		use[g] = u
		rest.CPU -= u.CPU
		rest.Memory -= min(u.Memory, rest.Memory)
	}
	rest.CPU = max(rest.CPU, 0)
	use[GroupSystem] = rest
	pt := LoadPoint{T: now.Unix(), Temp: temperature(or(l.Sys, "/sys")), Use: use}
	l.add(pt)
	l.unsaved = append(l.unsaved, pt)
	if len(l.unsaved) >= batch {
		l.save()
	}
}

func (l *Load) add(p LoadPoint) {
	l.points = append(l.points, p)
	old := p.T - int64(l.keep()/time.Second)
	if n := slices.IndexFunc(l.points, func(x LoadPoint) bool { return x.T > old }); n > 0 {
		l.points = slices.Delete(l.points, 0, n)
	}
}

// Seed puts points in (the demo server).
func (l *Load) Seed(points []LoadPoint) {
	l.mu.Lock()
	defer l.mu.Unlock()
	for _, p := range points {
		l.add(p)
	}
}

// Points is a copy of the kept points, oldest first.
func (l *Load) Points() []LoadPoint {
	l.mu.Lock()
	defer l.mu.Unlock()
	return slices.Clone(l.points)
}

// --- the file ---------------------------------------------------------------
//
// A line of JSON per sample. Lines are only added; a file with a day in it
// becomes FILE.old, so there is never more than two days on the disk.

// Save writes what is not written yet.
func (l *Load) Save() {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.save()
}

func (l *Load) save() {
	if l.File == "" || len(l.unsaved) == 0 {
		l.unsaved = nil
		return
	}
	if l.inFile >= int(l.keep()/l.interval()) && os.Rename(l.File, l.File+".old") == nil {
		l.inFile = 0
	}
	var b bytes.Buffer
	if l.torn {
		b.WriteByte('\n')
		l.torn = false
	}
	e := json.NewEncoder(&b)
	for _, p := range l.unsaved {
		_ = e.Encode(p)
	}
	l.inFile += len(l.unsaved)
	l.unsaved = nil // not written now is not written at all: the graph is not worth a full disk
	f, err := os.OpenFile(l.File, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	_, _ = f.Write(b.Bytes())
}

func (l *Load) read(now time.Time) {
	if l.File == "" {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	from, to := now.Add(-l.keep()).Unix(), now.Unix()
	for _, name := range []string{l.File + ".old", l.File} {
		f, err := os.Open(name)
		if err != nil {
			continue
		}
		n := 0
		sc := bufio.NewScanner(f)
		sc.Buffer(nil, 1<<20)
		for sc.Scan() {
			n++
			var p LoadPoint
			// A line cut by a power failure is skipped; one from the future
			// was written with a wrong clock.
			if json.Unmarshal(sc.Bytes(), &p) != nil || p.T <= from || p.T > to {
				continue
			}
			if k := len(l.points); k > 0 && l.points[k-1].T >= p.T {
				continue
			}
			l.points = append(l.points, p)
		}
		f.Close()
		l.inFile, l.torn = n, true
	}
}

// --- what a page shows ------------------------------------------------------

// GroupLoad is the day of one group.
type GroupLoad struct {
	ID        string  `json:"id"`
	CPU       float64 `json:"cpu"` // now
	Memory    uint64  `json:"memory"`
	Cache     uint64  `json:"cache"`
	CPUDay    float64 `json:"cpu_day"`    // the average of the time kept
	MemoryTop uint64  `json:"memory_top"` // the most in the time kept
	// One value per Times; null where the group did not run.
	CPUs     []*float64 `json:"cpus"`
	Memories []*uint64  `json:"memories"`
}

// Day is the load of the last day, ready to draw.
type Day struct {
	Step         int         `json:"step"`  // seconds between Times
	Times        []int64     `json:"times"` // unix s, the start of each step; a gap is a time the server was off
	Temperature  float64     `json:"temperature"`
	Temperatures []float64   `json:"temperatures"` // the highest of a step; 0 is unknown
	Groups       []GroupLoad `json:"groups"`       // who takes the most memory now comes first
}

// Day sums the points up in steps.
func (l *Load) Day(step time.Duration) Day {
	points := l.Points()
	s := int64(max(step, l.interval()) / time.Second)
	d := Day{Step: int(s), Times: []int64{}, Temperatures: []float64{}, Groups: []GroupLoad{}}
	if len(points) == 0 {
		return d
	}
	var ids []string
	for _, p := range points {
		if t := p.T - p.T%s; len(d.Times) == 0 || d.Times[len(d.Times)-1] != t {
			d.Times = append(d.Times, t)
			d.Temperatures = append(d.Temperatures, 0)
		}
		k := len(d.Temperatures) - 1
		d.Temperatures[k] = max(d.Temperatures[k], p.Temp)
		for id := range p.Use {
			if !slices.Contains(ids, id) {
				ids = append(ids, id)
			}
		}
	}
	last := points[len(points)-1]
	d.Temperature = last.Temp
	for _, id := range ids {
		now := last.Use[id]
		g := GroupLoad{ID: id, CPU: now.CPU, Memory: now.Memory, Cache: now.Cache,
			CPUs: make([]*float64, len(d.Times)), Memories: make([]*uint64, len(d.Times))}
		n := make([]int, len(d.Times)) // points of a step
		k := 0
		for _, p := range points {
			for d.Times[k] != p.T-p.T%s {
				k++
			}
			n[k]++
			u, there := p.Use[id]
			if !there {
				continue
			}
			g.CPUDay += u.CPU
			g.MemoryTop = max(g.MemoryTop, u.Memory)
			if g.CPUs[k] == nil {
				g.CPUs[k], g.Memories[k] = new(float64), new(uint64)
			}
			*g.CPUs[k] += u.CPU
			*g.Memories[k] = max(*g.Memories[k], u.Memory)
		}
		for i, c := range g.CPUs {
			if c != nil {
				*c = math.Round(*c/float64(n[i])*1e4) / 1e4
			}
		}
		g.CPUDay /= float64(len(points))
		d.Groups = append(d.Groups, g)
	}
	slices.SortFunc(d.Groups, func(a, b GroupLoad) int {
		switch {
		case a.Memory != b.Memory:
			if a.Memory > b.Memory {
				return -1
			}
			return 1
		}
		return strings.Compare(a.ID, b.ID)
	})
	return d
}

// --- files of the kernel ------------------------------------------------------

// keyed reads "name number" lines.
func keyed(path string) map[string]uint64 {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	out := map[string]uint64{}
	for line := range strings.Lines(string(b)) {
		if k, v, ok := strings.Cut(strings.TrimSpace(line), " "); ok {
			if n, err := strconv.ParseUint(v, 10, 64); err == nil {
				out[k] = n
			}
		}
	}
	return out
}

func single(path string) uint64 {
	b, err := os.ReadFile(path)
	if err != nil {
		return 0
	}
	n, _ := strconv.ParseUint(strings.TrimSpace(string(b)), 10, 64)
	return n
}

// temperature of the processor in °C, 0 when the machine does not tell (a
// virtual machine).
func temperature(sys string) float64 {
	chips, _ := filepath.Glob(filepath.Join(sys, "class/hwmon/hwmon*"))
	for _, chip := range chips {
		name, _ := os.ReadFile(filepath.Join(chip, "name"))
		switch strings.TrimSpace(string(name)) {
		case "coretemp", "k10temp", "zenpower", "cpu_thermal":
		default:
			continue
		}
		// temp1 is the whole processor: Package of Intel, Tctl of AMD.
		if t := float64(single(filepath.Join(chip, "temp1_input"))) / 1000; t > 0 && t < 150 {
			return math.Round(t*10) / 10
		}
	}
	return 0
}
