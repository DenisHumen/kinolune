// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

// Health states of a pool.
const (
	HealthOK         = "ok"
	HealthDegraded   = "degraded"
	HealthRebuilding = "rebuilding"
	HealthUnknown    = "unknown"
)

// Member states.
const (
	MemberOK         = "ok"
	MemberFailed     = "failed"
	MemberMissing    = "missing"
	MemberRebuilding = "rebuilding"
	MemberSpare      = "spare"
)

// Member is a disk of a pool.
type Member struct {
	Device string `json:"device,omitempty"`
	// Devid: btrfs' number of the device (what `btrfs replace` takes).
	Devid int    `json:"devid,omitempty"`
	State string `json:"state"`
	// Errors: read, write and checksum errors btrfs counted on it.
	Errors int `json:"errors,omitempty"`
}

// Health is how a pool is doing (DIST-017).
type Health struct {
	State string `json:"state"`
	// Rebuild: share of a running rebuild or replace done, 0–1; -1: none.
	Rebuild float64  `json:"rebuild"`
	Members []Member `json:"members"`
}

// MDHealth reads the array md (md127) from sysfs (sysBlock: /sys/block).
func MDHealth(sysBlock, md string) Health {
	dir := filepath.Join(sysBlock, md, "md")
	read := func(name string) string {
		b, _ := os.ReadFile(filepath.Join(dir, name))
		return strings.TrimSpace(string(b))
	}
	h := Health{State: HealthOK, Rebuild: -1}
	if read("array_state") == "" {
		return Health{State: HealthUnknown, Rebuild: -1}
	}
	devs, _ := filepath.Glob(filepath.Join(dir, "dev-*"))
	for _, d := range devs {
		state, _ := os.ReadFile(filepath.Join(d, "state"))
		m := Member{Device: "/dev/" + strings.TrimPrefix(filepath.Base(d), "dev-"), State: MemberOK}
		s := string(state)
		switch {
		case strings.Contains(s, "faulty"):
			m.State = MemberFailed
		case strings.Contains(s, "spare") && !strings.Contains(s, "in_sync"):
			m.State = MemberRebuilding
		case !strings.Contains(s, "in_sync"):
			m.State = MemberSpare
		}
		h.Members = append(h.Members, m)
	}
	degraded, _ := strconv.Atoi(read("degraded"))
	for range degraded - countFailed(h.Members) {
		h.Members = append(h.Members, Member{State: MemberMissing})
	}
	if degraded > 0 {
		h.State = HealthDegraded
	}
	if a := read("sync_action"); a == "recover" || a == "resync" || a == "reshape" {
		if done, total, ok := fraction(read("sync_completed")); ok {
			h.Rebuild = float64(done) / float64(total)
		}
		if a == "recover" || degraded > 0 {
			h.State = HealthRebuilding
		}
	}
	return h
}

func countFailed(ms []Member) int {
	n := 0
	for _, m := range ms {
		if m.State == MemberFailed {
			n++
		}
	}
	return n
}

// fraction parses sysfs' "123 / 456".
func fraction(s string) (uint64, uint64, bool) {
	a, b, ok := strings.Cut(s, "/")
	if !ok {
		return 0, 0, false
	}
	x, e1 := strconv.ParseUint(strings.TrimSpace(a), 10, 64)
	y, e2 := strconv.ParseUint(strings.TrimSpace(b), 10, 64)
	if e1 != nil || e2 != nil || y == 0 {
		return 0, 0, false
	}
	return x, y, true
}

var (
	totalRE   = regexp.MustCompile(`Total devices (\d+)`)
	devidRE   = regexp.MustCompile(`(?m)^\s*devid\s+(\d+)\s.*?path\s+(\S+)(.*)$`)
	statRE    = regexp.MustCompile(`(?m)^\[(\S+)\]\.(\w+_errs)\s+(\d+)`)
	percentRE = regexp.MustCompile(`([\d.]+)% done`)
)

// BtrfsHealth reads `btrfs filesystem show <mnt>`, `btrfs device stats
// <mnt>` and `btrfs replace status -1 <mnt>`. A device whose path is gone
// from /dev (exists) or that btrfs marks missing is missing.
func BtrfsHealth(show, stats, replace string, exists func(string) bool) Health {
	h := Health{State: HealthOK, Rebuild: -1}
	errs := map[string]int{}
	for _, m := range statRE.FindAllStringSubmatch(stats, -1) {
		if m[2] == "generation_errs" {
			continue
		}
		n, _ := strconv.Atoi(m[3])
		errs[m[1]] += n
	}
	seen := 0
	for _, m := range devidRE.FindAllStringSubmatch(show, -1) {
		id, _ := strconv.Atoi(m[1])
		mem := Member{Device: m[2], Devid: id, State: MemberOK, Errors: errs[m[2]]}
		switch {
		case strings.Contains(m[3], "MISSING") || strings.HasPrefix(m[2], "<") || !exists(m[2]):
			mem.State, mem.Device = MemberMissing, ""
		case mem.Errors > 0:
			mem.State = MemberFailed
		}
		h.Members = append(h.Members, mem)
		seen++
	}
	if t := totalRE.FindStringSubmatch(show); t != nil {
		total, _ := strconv.Atoi(t[1])
		for range total - seen {
			h.Members = append(h.Members, Member{State: MemberMissing})
		}
	}
	for _, m := range h.Members {
		if m.State != MemberOK {
			h.State = HealthDegraded
		}
	}
	if p := percentRE.FindStringSubmatch(replace); p != nil && !strings.Contains(replace, "finished") {
		v, _ := strconv.ParseFloat(p[1], 64)
		h.Rebuild, h.State = v/100, HealthRebuilding
	}
	return h
}

// mdName is the kernel name (md127) behind /dev/md/<pool>, or "".
func mdName(pool string) string {
	target, err := filepath.EvalSymlinks("/dev/md/" + pool)
	if err != nil {
		return ""
	}
	return filepath.Base(target)
}

// deviceExists: the device node is there.
func deviceExists(dev string) bool {
	_, err := os.Stat(dev)
	return err == nil
}

// Status of the pool (root: btrfs reads its devices through ioctls).
// exists tells whether a device node is there (nil: look in /dev).
func Status(ctx context.Context, run Runner, p Paths, pool string, exists func(string) bool) Health {
	if exists == nil {
		exists = deviceExists
	}
	if md := mdName(pool); md != "" {
		return MDHealth("/sys/block", md)
	}
	mnt := filepath.Join(p.Pools, pool)
	// By UUID: a pool that lost a disk at boot is not mounted, and its
	// mount point would show the filesystem under it.
	target := mnt
	if uuid := poolUUID(p, pool); uuid != "" {
		target = uuid
	}
	show, err := run.Run(ctx, "", "btrfs", "filesystem", "show", target)
	if err != nil {
		return Health{State: HealthUnknown, Rebuild: -1}
	}
	var stats, replace string
	if _, _, mounted := Usage(mnt); mounted {
		stats, _ = run.Run(ctx, "", "btrfs", "device", "stats", mnt)
		replace, _ = run.Run(ctx, "", "btrfs", "replace", "status", "-1", mnt)
	}
	return BtrfsHealth(show, stats, replace, exists)
}

// poolUUID is the filesystem UUID of pool from its mount unit.
func poolUUID(p Paths, pool string) string {
	for _, x := range List(p) {
		if x.Name == pool {
			return x.UUID
		}
	}
	return ""
}

// Replace puts the new disk in place of the failed or missing one of the
// pool: `mdadm --add` after removing what failed, or `btrfs replace` of
// the missing device. The rebuild runs on in the background; Status shows
// its progress.
func (c *Creator) Replace(ctx context.Context, pool string, disk Disk) error {
	if err := ValidName(pool); err != nil {
		return err
	}
	run := func(name string, args ...string) (string, error) {
		out, err := c.Run.Run(ctx, "", name, args...)
		if err != nil {
			return out, fmt.Errorf("%s %s: %w", name, strings.Join(args, " "), err)
		}
		return out, nil
	}
	if _, err := run("wipefs", "-a", disk.Path); err != nil {
		return err
	}
	if mdName(pool) != "" {
		md := "/dev/md/" + pool
		// Members that failed or vanished leave the array first; none is fine.
		_, _ = run("mdadm", md, "--remove", "failed")
		_, _ = run("mdadm", md, "--remove", "detached")
		_, err := run("mdadm", md, "--add", disk.Path)
		return err
	}
	h := Status(ctx, c.Run, c.Paths, pool, c.Exists)
	mnt := filepath.Join(c.Paths.Pools, pool)
	if _, _, mounted := Usage(mnt); !mounted && h.State == HealthDegraded {
		// Lost a disk before this boot: btrfs mounts it only degraded, and
		// only a mounted filesystem tells which devid is missing (BUG-358).
		uuid := poolUUID(c.Paths, pool)
		if uuid == "" {
			return errors.New("the pool's filesystem is unknown")
		}
		if _, err := run("mount", "-o", "degraded,subvolid=5,compress=zstd:1,noatime", "UUID="+uuid, mnt); err != nil {
			return err
		}
		h = Status(ctx, c.Run, c.Paths, pool, c.Exists)
	}
	devid := 0
	for _, m := range h.Members {
		if m.State != MemberOK && m.Devid > 0 {
			devid = m.Devid
			break
		}
	}
	if devid == 0 {
		return errors.New("no failed or missing disk to replace in this pool")
	}
	if _, err := run("btrfs", "replace", "start", "-f", strconv.Itoa(devid), disk.Path, mnt); err != nil {
		return err
	}
	// The media subvolume too, if it went down with the pool.
	media := c.unitName(filepath.Join(c.Paths.Media, pool))
	_, _ = run("systemctl", "start", media)
	return nil
}
