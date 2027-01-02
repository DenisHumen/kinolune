// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
)

// container is an app that was given a folder: while it runs it writes there
// whenever the helper asks anything of the system.
type container struct {
	next    Runner
	id, dir string
	running bool
	stops   int
	// wrote: what the folder has to hold in the end.
	wrote []string
}

func (c *container) Run(ctx context.Context, in, name string, args ...string) (string, error) {
	line := strings.Join(args, " ")
	if name == "systemctl" && strings.Contains(line, "kinolune-app-"+c.id) {
		switch args[0] {
		case "show":
			return "Id=kinolune-app-" + c.id + ".target\nLoadState=loaded\n", nil
		case "stop":
			c.running = false
			c.stops++
		case "start":
			c.running = true
		}
		return "", nil
	}
	out, err := c.next.Run(ctx, in, name, args...)
	if c.running {
		file := "from-the-container-" + name + string(rune('a'+len(c.wrote)))
		if os.WriteFile(filepath.Join(c.dir, file), []byte(file), 0o640) == nil {
			c.wrote = append(c.wrote, file)
		}
	}
	return out, err
}

func withContainer(t *testing.T, h *Helper, folder string) *container {
	t.Helper()
	dir := t.TempDir()
	a := apps.App{ID: "cloud", Title: "Cloud", Pool: "other", HasData: true, Autostart: true,
		Services: []apps.Service{{Name: "main", Image: "nginx", Digest: "sha256:" + strings.Repeat("a", 64), Mounts: []apps.Mount{{Folder: folder, Target: "/files", Write: true}}}}}
	c := &container{next: h.Run, id: a.ID, dir: folder, running: true}
	h.Run = c
	h.AppManager = &apps.Manager{Run: c, Lock: dir + "/lock", Usage: h.Usage,
		Render: apps.RenderConfig{Quadlets: dir + "/quadlets", Units: dir + "/units", State: dir + "/state", Pools: h.Storage.Pools, Folders: dir + "/run", Helper: "helper"}}
	b, err := json.Marshal(a)
	must(t, err)
	must(t, os.MkdirAll(dir+"/state", 0o700))
	must(t, os.WriteFile(dir+"/state/cloud.json", b, 0o600))
	return c
}

// A container writes into a shared folder past Samba, also when the folder is
// closed for the move: nothing of that may go with the old files (BUG-925).
func TestFolderMoveKeepsWhatAContainerWrites(t *testing.T) {
	h, _, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write})
	old := f.Path(h.Storage.Pools)
	must(t, os.WriteFile(old+"/mine", []byte("mine"), 0o640))
	c := withContainer(t, h, old)
	startMove(t, h, f)
	must(t, h.MoveFolder(ctx, f.ID))
	s, err := samba.LoadSettings(h.Paths.Settings)
	must(t, err)
	now := s.Folders[0].Path(h.Storage.Pools)
	if now == old {
		t.Fatal("not moved")
	}
	for _, n := range append([]string{"mine"}, c.wrote...) {
		if _, err := os.Stat(now + "/" + n); err != nil {
			t.Error("lost:", err)
		}
	}
	if len(c.wrote) == 0 || c.stops != 1 || !c.running {
		t.Errorf("%+v", c)
	}
	if a, err := h.AppManager.Load("cloud"); err != nil || !slices.Equal(a.Folders(), []string{now}) {
		t.Error("it is not given the moved folder:", a.Folders(), err)
	}
}

// A move that does not work out: the container goes on where it was.
func TestFolderMoveFailsAndTheContainerGoesOn(t *testing.T) {
	h, r, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write})
	old := f.Path(h.Storage.Pools)
	c := withContainer(t, h, old)
	startMove(t, h, f)
	r.fail["btrfs filesystem sync"] = true
	if h.MoveFolder(ctx, f.ID) == nil {
		t.Fatal("moved")
	}
	a, err := h.AppManager.Load("cloud")
	if err != nil || !c.running || !slices.Equal(a.Folders(), []string{old}) {
		t.Errorf("%+v %v %v", c, a.Folders(), err)
	}
}

// Putting a whole storage back: a container would write into the state that is
// deleted after it. Only who has a folder of this part is stopped (BUG-924).
func TestRollbackStopsContainersOfTheFolder(t *testing.T) {
	for _, x := range []struct {
		sub   string
		stops int
	}{{"media", 1}, {"shares", 0}} {
		h, _, _ := folderHelper(t)
		dir := filepath.Join(h.Storage.Pools, "tank/media/Films")
		must(t, os.MkdirAll(dir, 0o755))
		c := withContainer(t, h, dir)
		at, seen := h.Run, false
		h.Run = runnerFunc(func(ctx context.Context, in, name string, args ...string) (string, error) {
			if name == "btrfs" && slices.Contains(args, "snapshot") {
				seen = true
				if c.running != (x.stops == 0) {
					t.Errorf("%s: running %v", x.sub, c.running)
				}
				return "", errors.New("enough for this test")
			}
			return at.Run(ctx, in, name, args...)
		})
		h.Snapshots = &snapshots.Manager{Run: h.Run, Paths: h.Storage, Dir: t.TempDir(), Usage: h.Usage}
		id := "20261220T140000Z"
		must(t, os.MkdirAll(filepath.Join(h.Storage.Pools, "tank/snapshots", x.sub, id), 0o755))
		_, err := h.snapshotOp(ctx, Request{Op: OpSnapshotRollback, Pool: "tank", SnapshotRef: SnapshotRef{Subvolume: x.sub, Snapshot: id}})
		if err == nil || !seen || c.stops != x.stops || !c.running {
			t.Errorf("%s: %v, seen %v, %+v", x.sub, err, seen, c)
		}
	}
}
