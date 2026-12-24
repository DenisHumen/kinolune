// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"errors"
	"io/fs"
	"math"
	"path/filepath"
	"slices"
	"syscall"
	"time"
)

// Space. Over High versions go, but only those that hold space: until under
// Low when that can be reached at all, else (the files of today fill the
// pool) not before Full, when writing is about to stop.
const (
	High = 0.85
	Low  = 0.80
	Full = 0.97
	// after Full versions go until this
	almostFull = 0.95
)

const (
	// replan: a pool where deleting would not help is not looked at again
	// for this long; the look is a walk over all files of old versions.
	replan = 6 * time.Hour
	// stuckFor: an estimate that turned out wrong is not repeated.
	stuckFor = 30 * 24 * time.Hour
)

type fileID struct {
	size  int64
	mtime int64
}

// files calls each for the regular files of dir; bytes is what they take.
func files(ctx context.Context, dir string, each func(ino uint64, id fileID, bytes int64)) error {
	return filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil {
			if p == dir {
				return err
			}
			return nil
		}
		if !d.Type().IsRegular() {
			return nil
		}
		if fi, err := d.Info(); err == nil {
			if st, ok := fi.Sys().(*syscall.Stat_t); ok {
				each(st.Ino, fileID{fi.Size(), fi.ModTime().UnixNano()}, st.Blocks*512)
			}
		}
		return nil
	})
}

// Stuck: deleting versions of a folder freed much less than its files said:
// their blocks are shared with files of today.
type Stuck struct {
	At time.Time `json:"at"`
	// Level 1: files rewritten in place are not counted; 2: nothing is.
	Level int `json:"level"`
}

func (s Settings) stuck(k string, now time.Time) int {
	if x := s.Stuck[k]; !x.At.After(now) && now.Sub(x.At) < stuckFor {
		return x.Level
	}
	return 0
}

// step is a run of versions that free something only together.
type step struct {
	sv    string
	ts    []time.Time
	frees int64
}

func (x step) last() time.Time { return x.ts[len(x.ts)-1] }

// spare: the versions of sv that may go for want of space, oldest first: not
// in the protected days and never the newest.
func (m *Manager) spare(pool, sv string, s Settings) []time.Time {
	pol := s.policy(pool, sv)
	var out []time.Time
	for i, t := range m.times(pool, sv) {
		if i > 0 && !pol.Protected(t, m.now()) {
			out = append(out, t)
		}
	}
	slices.Reverse(out)
	return out
}

// steps of sv: what its spare versions hold that neither the files of today
// nor the versions that stay do. A file keeps its inode in every version, and
// btrfs gives a number only once: a file that is in a spare version and in no
// later one is gone from all later ones, so one of those is enough to ask
// (and the live folder, whose old files a rollback brings back).
func (m *Manager) steps(ctx context.Context, pool, sv string, s Settings, least int64) ([]step, error) {
	spare := m.spare(pool, sv, s)
	stuck := s.stuck(pool+"/"+sv, m.now())
	if len(spare) == 0 || stuck > 1 {
		return nil, nil
	}
	type key struct {
		ino uint64
		id  fileID
	}
	stay, inodes := map[key]bool{}, map[uint64]bool{}
	next := m.times(pool, sv)
	slices.Reverse(next)
	for _, dir := range []string{filepath.Join(m.pool(pool), sv), m.PathOf(pool, sv, next[len(spare)].Format(Layout))} {
		if err := files(ctx, dir, func(i uint64, id fileID, _ int64) { stay[key{i, id}], inodes[i] = true, true }); err != nil {
			return nil, err
		}
	}
	type held struct {
		first, last int
		bytes       int64
	}
	only := map[key]held{}
	for n, t := range spare {
		err := files(ctx, m.PathOf(pool, sv, t.Format(Layout)), func(i uint64, id fileID, bytes int64) {
			k := key{i, id}
			if stay[k] || stuck > 0 && inodes[i] {
				return
			}
			h, ok := only[k]
			if !ok {
				h = held{first: n, bytes: bytes}
			}
			h.last = n
			only[k] = h
		})
		if err != nil {
			return nil, err
		}
	}
	frees, first := make([]int64, len(spare)), make([]int, len(spare))
	for i := range first {
		first[i] = i
	}
	for _, h := range only {
		frees[h.last] += h.bytes
		first[h.last] = min(first[h.last], h.first)
	}
	var out []step
	from, sum, done := math.MaxInt, int64(0), 0
	for i := range spare {
		if frees[i] == 0 {
			continue
		}
		from, sum = min(from, first[i]), sum+frees[i]
		if sum < least {
			continue
		}
		out = append(out, step{sv, spare[max(from, done) : i+1], sum})
		from, sum, done = math.MaxInt, 0, i+1
	}
	return out, nil
}

// clean deletes the versions the policy no longer keeps, then those that
// hold space the pool needs. live: the pool stays full, and it is the files
// of today that fill it. The lock is taken for each deletion only.
func (m *Manager) clean(ctx context.Context, pool string) (live bool, err error) {
	gone := false
	for _, sv := range Subvolumes {
		for _, t := range m.Load().policy(pool, sv).Expired(m.times(pool, sv), m.now()) {
			if ok, err := m.remove(ctx, pool, sv, t); err != nil || !ok {
				return false, err
			}
			gone = true
		}
	}
	if gone {
		m.settle(ctx, pool)
	}
	size, free, _ := m.usage(m.pool(pool))
	if used(size, free) <= High {
		return false, nil
	}
	s := m.Load()
	if at, ok := s.Looked[pool]; ok && used(size, free) < Full && m.now().Sub(at) < replan && !at.After(m.now()) {
		return true, nil
	}
	var all []step
	var total int64
	for _, sv := range Subvolumes {
		// A thousandth of the pool is the least worth a version.
		x, err := m.steps(ctx, pool, sv, s, max(int64(size/1000), 1<<20))
		if errors.Is(err, fs.ErrNotExist) {
			return false, nil // a version was deleted meanwhile: the next run
		}
		if err != nil {
			return false, err
		}
		for _, st := range x {
			total += st.frees
		}
		all = append(all, x...)
	}
	slices.SortStableFunc(all, func(a, b step) int { return a.last().Compare(b.last()) })
	goal := Low
	if used(size, free+uint64(total)) > High {
		live = true
		if goal = almostFull; used(size, free) < Full {
			all = nil
		}
	}
	n := 0
	for _, x := range all {
		if used(size, free) <= goal {
			break
		}
		for _, t := range x.ts {
			ok, err := m.remove(ctx, pool, x.sv, t)
			if err != nil || !ok {
				return live, err
			}
			n++
		}
		m.settle(ctx, pool)
		was := free
		size, free, _ = m.usage(m.pool(pool))
		if int64(free)-int64(was) < x.frees/10 {
			live = true
			m.log().Warn("deleting versions freed less than expected", "pool", pool, "subvolume", x.sv, "expected", x.frees, "freed", int64(free)-int64(was))
			if err := m.change(ctx, func(s *Settings) {
				k := pool + "/" + x.sv
				s.Stuck[k] = Stuck{At: m.now().UTC(), Level: s.stuck(k, m.now()) + 1}
			}); err != nil {
				return live, err
			}
			break
		}
	}
	m.pruned(pool, n)
	return live, m.change(ctx, func(s *Settings) {
		delete(s.Looked, pool)
		if live {
			s.Looked[pool] = m.now().UTC()
		}
	})
}

// remove a version unless the cleaning was stopped meanwhile.
func (m *Manager) remove(ctx context.Context, pool, sv string, t time.Time) (ok bool, err error) {
	err = Flock(ctx, m.lockFile(), Forever, func() error {
		if _, paused := m.Load().Paused[pool]; paused {
			return nil
		}
		ok = true
		return m.Delete(ctx, pool, sv, t.Format(Layout))
	})
	return ok, err
}

// change the settings under the lock.
func (m *Manager) change(ctx context.Context, f func(*Settings)) error {
	return Flock(ctx, m.lockFile(), Forever, func() error {
		s := m.Load()
		f(&s)
		return m.save(s)
	})
}

func used(size, free uint64) float64 {
	if size == 0 {
		return 0
	}
	return 1 - float64(free)/float64(size)
}
