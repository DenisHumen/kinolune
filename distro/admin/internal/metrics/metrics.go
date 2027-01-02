// SPDX-License-Identifier: MPL-2.0

// Package metrics keeps the last hour of the machine's load for the graphs
// of the admin's node summary (DIST-040), like the resource graphs of
// Proxmox: CPU, memory, network and disk throughput, one sample every
// Interval, read from /proc. Nothing is written to disk.
package metrics

import (
	"bufio"
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Point is one sample. Rates are per second over the last interval.
type Point struct {
	T         int64   `json:"t"`          // unix ms
	CPU       float64 `json:"cpu"`        // 0..1 of all cores
	MemUsed   uint64  `json:"mem_used"`   // bytes
	MemTotal  uint64  `json:"mem_total"`  // bytes
	NetRx     float64 `json:"net_rx"`     // bytes/s, all interfaces but loopback
	NetTx     float64 `json:"net_tx"`     // bytes/s
	DiskRead  float64 `json:"disk_read"`  // bytes/s, whole disks
	DiskWrite float64 `json:"disk_write"` // bytes/s
}

// Sampler samples /proc and keeps the last Keep points.
type Sampler struct {
	Proc     string        // default /proc
	Interval time.Duration // default 10 s
	Keep     int           // default 360 (an hour of 10 s)

	mu     sync.Mutex
	points []Point
	last   *raw
}

// raw counters of one reading.
type raw struct {
	at                time.Time
	cpuBusy, cpuAll   uint64
	rx, tx            uint64
	sectRd, sectWr    uint64
	memUsed, memTotal uint64
	cores             int
}

func (s *Sampler) proc() string {
	if s.Proc == "" {
		return "/proc"
	}
	return s.Proc
}

func (s *Sampler) interval() time.Duration {
	if s.Interval <= 0 {
		return 10 * time.Second
	}
	return s.Interval
}

func (s *Sampler) keep() int {
	if s.Keep <= 0 {
		return 360
	}
	return s.Keep
}

// Run samples until ctx ends.
func (s *Sampler) Run(ctx context.Context) {
	s.Sample(time.Now())
	t := time.NewTicker(s.interval())
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-t.C:
			s.Sample(now)
		}
	}
}

// Sample takes one reading; the first one only sets the baseline.
func (s *Sampler) Sample(now time.Time) {
	r := read(s.proc())
	r.at = now
	s.mu.Lock()
	defer s.mu.Unlock()
	if p := s.last; p != nil {
		dt := r.at.Sub(p.at).Seconds()
		if dt > 0 {
			pt := Point{T: now.UnixMilli(), MemUsed: r.memUsed, MemTotal: r.memTotal}
			if all := sub(r.cpuAll, p.cpuAll); all > 0 {
				pt.CPU = float64(sub(r.cpuBusy, p.cpuBusy)) / float64(all)
			}
			pt.NetRx = float64(sub(r.rx, p.rx)) / dt
			pt.NetTx = float64(sub(r.tx, p.tx)) / dt
			pt.DiskRead = float64(sub(r.sectRd, p.sectRd)) * 512 / dt
			pt.DiskWrite = float64(sub(r.sectWr, p.sectWr)) * 512 / dt
			s.add(pt)
		}
	}
	s.last = &r
}

func (s *Sampler) add(p Point) {
	s.points = append(s.points, p)
	if over := len(s.points) - s.keep(); over > 0 {
		s.points = append(s.points[:0:0], s.points[over:]...)
	}
}

// Seed puts points in (the demo server).
func (s *Sampler) Seed(points []Point) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, p := range points {
		s.add(p)
	}
}

// Points is a copy of the kept points, oldest first.
func (s *Sampler) Points() []Point {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]Point(nil), s.points...)
}

// IntervalSeconds of the samples.
func (s *Sampler) IntervalSeconds() int { return int(s.interval() / time.Second) }

func sub(a, b uint64) uint64 {
	if a < b { // counter reset (a reboot is a new process anyway)
		return 0
	}
	return a - b
}

func read(proc string) raw {
	var r raw
	if b, err := os.ReadFile(filepath.Join(proc, "stat")); err == nil {
		line, _, _ := bytes.Cut(b, []byte("\n"))
		f := strings.Fields(string(line))
		if len(f) > 4 && f[0] == "cpu" {
			var all uint64
			for i, v := range f[1:] {
				n, _ := strconv.ParseUint(v, 10, 64)
				all += n
				if i != 3 && i != 4 { // idle, iowait
					r.cpuBusy += n
				}
			}
			r.cpuAll = all
		}
		for line := range bytes.Lines(b) { // cpu0, cpu1, …
			if len(line) > 3 && bytes.HasPrefix(line, []byte("cpu")) && line[3] >= '0' && line[3] <= '9' {
				r.cores++
			}
		}
	}
	if b, err := os.ReadFile(filepath.Join(proc, "meminfo")); err == nil {
		var avail uint64
		for _, line := range strings.Split(string(b), "\n") {
			f := strings.Fields(line)
			if len(f) < 2 {
				continue
			}
			n, _ := strconv.ParseUint(f[1], 10, 64)
			switch f[0] {
			case "MemTotal:":
				r.memTotal = n * 1024
			case "MemAvailable:":
				avail = n * 1024
			}
		}
		if r.memTotal >= avail {
			r.memUsed = r.memTotal - avail
		}
	}
	if f, err := os.Open(filepath.Join(proc, "net/dev")); err == nil {
		sc := bufio.NewScanner(f)
		for sc.Scan() {
			name, rest, ok := strings.Cut(sc.Text(), ":")
			name = strings.TrimSpace(name)
			if !ok || name == "lo" {
				continue
			}
			v := strings.Fields(rest)
			if len(v) >= 9 {
				rx, _ := strconv.ParseUint(v[0], 10, 64)
				tx, _ := strconv.ParseUint(v[8], 10, 64)
				r.rx += rx
				r.tx += tx
			}
		}
		f.Close()
	}
	if f, err := os.Open(filepath.Join(proc, "diskstats")); err == nil {
		sc := bufio.NewScanner(f)
		for sc.Scan() {
			v := strings.Fields(sc.Text())
			if len(v) < 10 || !wholeDisk(v[2]) {
				continue
			}
			rd, _ := strconv.ParseUint(v[5], 10, 64)
			wr, _ := strconv.ParseUint(v[9], 10, 64)
			r.sectRd += rd
			r.sectWr += wr
		}
		f.Close()
	}
	return r
}

// wholeDisk: sda, vdb, nvme0n1, mmcblk0 — not their partitions, md arrays
// or device-mapper volumes (their reads are the disks' reads again).
func wholeDisk(name string) bool {
	switch {
	case strings.HasPrefix(name, "nvme"), strings.HasPrefix(name, "mmcblk"):
		return !strings.Contains(name[4:], "p")
	case strings.HasPrefix(name, "sd"), strings.HasPrefix(name, "vd"), strings.HasPrefix(name, "hd"), strings.HasPrefix(name, "xvd"):
		last := name[len(name)-1]
		return last < '0' || last > '9'
	}
	return false
}
