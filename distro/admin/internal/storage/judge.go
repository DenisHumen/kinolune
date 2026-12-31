// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"cmp"
	"context"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// Why a pool that is not mounted stays so; the pages have words for each.
const (
	ProblemMissing = "disk_missing" // a disk is not there: replace it
	ProblemTwoSame = "two_same"     // two disks say they are the same one, equally new
	ProblemAge     = "disk_older"   // a disk holds older data and nothing says why
	ProblemRefused = "refused"      // btrfs does not mount it, or its records cannot be read
	ProblemCheck   = "check_failed" // mounted, but the copies are not the same after the check
)

// member is what the superblock of a disk says about itself.
type member struct {
	Dev   string
	Devid int    // 0: the target of a replacement that has not ended
	Gen   uint64 // grows with every commit: the disk with the highest one is up to date
	Total int    // disks the pool has
	Log   bool   // a mount writes: it plays back what a power cut left
}

// history is what the up to date disk remembers of the others.
type history struct {
	Errors      map[int]bool // devids that had errors: such a disk dropped out
	ReplaceFrom int          // the disk an unfinished replacement was to replace; 0: none
	Alone       uint64       // the pool wrote without a disk since this generation; 0: no
}

// verdict on a pool that is not mounted.
type verdict struct {
	Problem string   // not "": do not mount
	Mount   string   // an up to date disk of the pool
	Check   bool     // a disk holds older data: compare both copies afterwards
	Cancel  bool     // an unfinished replacement whose new disk cannot be used
	Old     []string // disks that were replaced earlier and are still in the machine
	// One (with ProblemMissing): only one disk is not there and the others are
	// clear: from Mount the pool opens for reading (BUG-421).
	One   bool
	Gen   uint64 // the generation of Mount
	Write bool   // even a mount for reading writes (member.Log)
}

// judge decides whether a pool may be mounted, and from which disk. It only
// reads; everything that is not clear is a reason to leave the pool alone.
func judge(disks []member, h history) verdict {
	var v verdict
	target := false
	byID := map[int][]member{}
	var newest member
	for _, d := range disks {
		if d.Devid == 0 {
			target = true
			continue
		}
		byID[d.Devid] = append(byID[d.Devid], d)
		if d.Gen > newest.Gen {
			newest = d
		}
	}
	if newest.Dev == "" {
		return verdict{Problem: ProblemRefused}
	}
	// A power cut right after a disk was taken out (DIST-046): it still names
	// itself a disk of the pool, only as it was a moment before.
	var behind []int
	for id, same := range byID {
		if !slices.ContainsFunc(same, func(d member) bool { return d.Gen == newest.Gen }) {
			behind = append(behind, id)
		}
	}
	if extra := len(byID) - newest.Total; extra > 0 && extra == len(behind) {
		for _, id := range behind {
			for _, d := range byID[id] {
				v.Old = append(v.Old, d.Dev)
			}
			delete(byID, id)
		}
	}
	ids := make([]int, 0, len(byID))
	for id := range byID {
		ids = append(ids, id)
	}
	slices.Sort(ids)
	for _, id := range ids {
		same := byID[id]
		slices.SortFunc(same, func(a, b member) int { return cmp.Compare(b.Gen, a.Gen) })
		if len(same) > 1 && same[0].Gen == same[1].Gen {
			return verdict{Problem: ProblemTwoSame}
		}
		for _, d := range same[1:] {
			v.Old = append(v.Old, d.Dev)
		}
		switch behind := newest.Gen - same[0].Gen; {
		case behind == 0:
		case behind == 1, h.Errors[id], h.ReplaceFrom == id, h.Alone != 0 && same[0].Gen+1 >= h.Alone:
			// One commit is what a power cut leaves; more needs a reason.
			v.Check = true
		default:
			return verdict{Problem: ProblemAge, Old: v.Old}
		}
	}
	if len(ids) != newest.Total {
		missing := verdict{Problem: ProblemMissing, Old: v.Old}
		if newest.Total-len(ids) == 1 && !target && h.ReplaceFrom == 0 && !v.Check {
			missing.One, missing.Mount, missing.Gen, missing.Write = true, newest.Dev, newest.Gen, newest.Log
		}
		return missing
	}
	v.Mount, v.Gen = newest.Dev, newest.Gen
	if h.ReplaceFrom != 0 {
		// With its new disk btrfs goes on by itself.
		v.Cancel = !target
		v.Check = true
	}
	return v
}

var (
	superRE   = regexp.MustCompile(`(?m)^(fsid|generation|log_root|num_devices|dev_item\.devid)\s+(\S+)`)
	devStatRE = regexp.MustCompile(`key \(DEV_STATS PERSISTENT_ITEM (\d+)\)[^\n]*\n[^\n]*\n[^\n]*\n\s*write_errs (\d+) read_errs (\d+) flush_errs (\d+) corruption_errs (\d+)`)
	devReplRE = regexp.MustCompile(`key \(0 DEV_REPLACE 0\)[^\n]*\n\s*src devid (\d+)[^\n]*\n\s*state (\w+)`)
)

// parseSuper reads `btrfs inspect-internal dump-super` of dev.
func parseSuper(dev, uuid, out string) (member, bool) {
	f := map[string]string{}
	for _, m := range superRE.FindAllStringSubmatch(out, -1) {
		f[m[1]] = m[2]
	}
	gen, err1 := strconv.ParseUint(f["generation"], 10, 64)
	id, err2 := strconv.Atoi(f["dev_item.devid"])
	total, err3 := strconv.Atoi(f["num_devices"])
	return member{Dev: dev, Devid: id, Gen: gen, Total: total, Log: f["log_root"] != "" && f["log_root"] != "0"}, f["fsid"] == uuid && err1 == nil && err2 == nil && err3 == nil
}

// parseHistory reads `btrfs inspect-internal dump-tree -t dev` of a disk.
func parseHistory(out string) history {
	h := history{Errors: map[int]bool{}}
	for _, m := range devStatRE.FindAllStringSubmatch(out, -1) {
		if id, _ := strconv.Atoi(m[1]); id != 0 && strings.Trim(m[2]+m[3]+m[4]+m[5], "0") != "" {
			h.Errors[id] = true
		}
	}
	if m := devReplRE.FindStringSubmatch(out); m != nil && (m[2] == "STARTED" || m[2] == "SUSPENDED") {
		h.ReplaceFrom, _ = strconv.Atoi(m[1])
	}
	return h
}

// look reads what all disks with the filesystem uuid say. Nothing is mounted
// and nothing is written.
func look(ctx context.Context, run Runner, p Paths, uuid string) verdict {
	out, _ := run.Run(ctx, "", "blkid", "-c", "/dev/null", "-t", "UUID="+uuid, "-o", "device")
	var disks []member
	var newest member
	for _, dev := range strings.Fields(out) {
		super, err := run.Run(ctx, "", "btrfs", "inspect-internal", "dump-super", dev)
		m, ok := parseSuper(dev, uuid, super)
		if err != nil || !ok {
			return verdict{Problem: ProblemRefused}
		}
		disks = append(disks, m)
		if m.Devid != 0 && m.Gen > newest.Gen {
			newest = m
		}
	}
	if newest.Dev == "" {
		return verdict{Problem: ProblemMissing}
	}
	tree, err := run.Run(ctx, "", "btrfs", "inspect-internal", "dump-tree", "-t", "dev", newest.Dev)
	if err != nil {
		return verdict{Problem: ProblemRefused}
	}
	h := parseHistory(tree)
	h.Alone = p.alone(uuid)
	return judge(disks, h)
}
