// SPDX-License-Identifier: MPL-2.0

package archive

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Found is an archive on the disks that the system does not know: the system
// was installed anew, or the disks came from another computer.
type Found struct {
	Archive
	// Missing: disks of it that are not here.
	Missing int `json:"missing"`
}

const noteFile = "kinolune-archive.json"

var (
	slotRE = regexp.MustCompile(`^(parity|d[1-9][0-9]?)$`)
	uuidRE = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)
)

// valid: a note comes from a disk that anybody could have written, and its
// words go into units.
func (a Archive) valid() bool {
	if storage.ValidName(a.Name) != nil || storage.ValidTitle(a.Title) != nil || len(a.data()) == 0 || len(a.Disks) > MaxDisks+1 || a.disk(ParitySlot) == nil {
		return false
	}
	seen := map[string]bool{}
	for _, d := range a.Disks {
		if !slotRE.MatchString(d.Slot) || !uuidRE.MatchString(d.UUID) || seen[d.Slot] || seen[d.UUID] {
			return false
		}
		seen[d.Slot], seen[d.UUID] = true, true
	}
	return true
}

// Find looks for archives that are not connected.
func (m *Manager) Find(ctx context.Context) ([]Found, error) {
	out, err := m.run(ctx, "lsblk", "-J", "-o", "PATH,UUID,LABEL,MOUNTPOINT")
	if err != nil {
		return nil, err
	}
	var rep struct {
		Blocks []block `json:"blockdevices"`
	}
	if err := json.Unmarshal([]byte(out), &rep); err != nil {
		return nil, fmt.Errorf("lsblk: %w", err)
	}
	known, here := UUIDs(m.Paths), map[string]bool{}
	var look []block
	var walk func([]block)
	walk = func(bs []block) {
		for _, b := range bs {
			walk(b.Children)
			if here[b.UUID] = true; strings.HasPrefix(b.Label, "archive-") && !known[b.UUID] && b.Mount == "" {
				look = append(look, b)
			}
		}
	}
	walk(rep.Blocks)
	found := []Found{}
	for _, b := range look {
		a, err := m.note(ctx, b.Path)
		if err != nil || !a.valid() || !slices.ContainsFunc(a.Disks, func(d Disk) bool { return d.UUID == b.UUID }) {
			continue
		}
		if slices.ContainsFunc(found, func(f Found) bool { return f.disk(ParitySlot).UUID == a.disk(ParitySlot).UUID }) {
			continue
		}
		f := Found{Archive: a}
		for _, d := range a.Disks {
			if !here[d.UUID] {
				f.Missing++
			}
		}
		found = append(found, f)
	}
	return found, nil
}

type block struct {
	Path     string  `json:"path"`
	UUID     string  `json:"uuid"`
	Label    string  `json:"label"`
	Mount    string  `json:"mountpoint"`
	Children []block `json:"children"`
}

// note reads what a disk belongs to.
func (m *Manager) note(ctx context.Context, dev string) (a Archive, err error) {
	tmp := filepath.Join(m.Paths.Work, "look")
	if err := os.MkdirAll(tmp, 0o700); err != nil {
		return a, err
	}
	defer os.Remove(tmp)
	if _, err := m.run(ctx, "mount", "-o", "ro,nosuid,nodev,noexec", dev, tmp); err != nil {
		return a, err
	}
	defer m.run(ctx, "umount", tmp) //nolint:errcheck // read-only
	root, err := os.OpenRoot(tmp)
	if err != nil {
		return a, err
	}
	defer root.Close()
	fi, err := root.Lstat(noteFile)
	if err != nil {
		return a, err
	}
	if !fi.Mode().IsRegular() || fi.Size() > 64<<10 {
		return a, fmt.Errorf("%s: no note", dev)
	}
	b, err := root.ReadFile(noteFile)
	if err != nil {
		return a, err
	}
	return a, json.Unmarshal(b, &a)
}

// BringIn connects the archive that has the disk uuid, as name.
func (m *Manager) BringIn(ctx context.Context, uuid, name string) error {
	if err := storage.ValidName(name); err != nil {
		return err
	}
	all, err := m.Find(ctx)
	if err != nil {
		return err
	}
	i := slices.IndexFunc(all, func(f Found) bool {
		return slices.ContainsFunc(f.Disks, func(d Disk) bool { return d.UUID == uuid })
	})
	if i < 0 {
		return fmt.Errorf("no archive on %q", uuid)
	}
	if all[i].Missing > 0 {
		return refuse(RefuseMissing)
	}
	a := all[i].Archive
	a.Name = name
	if _, ok := Get(m.Paths, name); ok || !emptyDir(m.Paths.mount(a)) {
		return refuse("name_taken")
	}
	if err := m.write(ctx, a); err != nil {
		return err
	}
	if err := m.up(ctx, a); err != nil {
		return err
	}
	// The people of another computer have other numbers.
	for _, d := range a.data() {
		if err := m.own(ctx, m.Paths.files(a, d.Slot)); err != nil {
			return err
		}
	}
	return m.Start(ctx, a, JobSync)
}
