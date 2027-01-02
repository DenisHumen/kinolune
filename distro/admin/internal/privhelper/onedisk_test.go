// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
)

const dataUUID = "11111111-2222-3333-4444-555555555555"

// lateDisk is udev that shows the disk only when it is asked to look again.
type lateDisk struct {
	*fakeRunner
	link string
}

func (l *lateDisk) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	if name == "udevadm" && args[0] == "trigger" {
		_ = os.WriteFile(l.link, nil, 0o600)
	}
	return l.fakeRunner.Run(ctx, stdin, name, args...)
}

// oneDisk is a computer whose storage was made at an earlier start.
func oneDisk(t *testing.T) (*Helper, *fakeRunner) {
	t.Helper()
	h, r, dir := newHelper(t)
	h.Paths.Install = filepath.Join(dir, "install.json")
	h.Paths.Lock = filepath.Join(dir, "users.lock")
	h.Storage.Units, h.Storage.Pools = filepath.Join(dir, "units"), filepath.Join(dir, "pools")
	h.Storage.Media, h.Storage.Work, h.Storage.ByUUID = h.Paths.Media, filepath.Join(dir, "work"), filepath.Join(dir, "by-uuid")
	must(t, os.MkdirAll(h.Storage.Units, 0o755))
	must(t, os.MkdirAll(h.Storage.ByUUID, 0o755))
	must(t, os.MkdirAll(h.Paths.TimeMachine+"/anna", 0o755))
	must(t, os.WriteFile(h.Paths.Install, []byte(`{"data_pool":{"name":"media","uuid":"`+dataUUID+`"}}`), 0o600))
	top := filepath.Join(h.Storage.Pools, "media")
	unit := strings.ReplaceAll(strings.Trim(top, "/"), "/", "-") + ".mount"
	must(t, os.WriteFile(filepath.Join(h.Storage.Units, unit), []byte("[Mount]\nWhat=/dev/disk/by-uuid/"+dataUUID+"\nWhere="+top+"\n"), 0o600))
	h.Snapshots = &snapshots.Manager{Run: r, Paths: h.Storage, Dir: dir + "/state", System: dir + "/system", Users: h.Paths.Users,
		Usage: func(string) (uint64, uint64, bool) { return 1, 1, false }}
	return h, r
}

// BUG-866: the disk may come a moment after the service has started.
func TestPlaceFilesWaitsForTheDisk(t *testing.T) {
	h, r := oneDisk(t)
	link := filepath.Join(h.Storage.ByUUID, dataUUID)
	h.Run = &lateDisk{r, link}
	// The personal folders are in place, only the copies of Macs are not.
	h.Snapshots.Usage = func(dir string) (uint64, uint64, bool) { return 1, 1, dir == h.Paths.Users }
	must(t, h.PlaceFiles(ctx))
	if log := strings.Join(r.argvs(), "\n"); !strings.Contains(log, "subvol=/@timemachine "+link+" "+h.Paths.TimeMachine) {
		t.Errorf("the copies stay on the system's part:\n%s", log)
	}
}

// BUG-869: whatever the Macs copy, a part of the disk stays for the rest.
func TestMacsLimit(t *testing.T) {
	dir := t.TempDir()
	const disk = 900 << 30
	limit := func() uint64 { return macsLimit(dir, disk) }
	must(t, os.Mkdir(dir+"/anna", 0o700))
	if got := limit(); got != 300 {
		t.Errorf("nobody has copies yet: %d", got)
	}
	for i, who := range []string{"anna", "boris", "carla", "dina", "erik"} {
		must(t, os.MkdirAll(filepath.Join(dir, who, "mac.sparsebundle"), 0o700))
		n := uint64(i + 1)
		if got := limit(); got != 900/(n+2) || got*n >= 900*3/4 {
			t.Errorf("%d people: %d GiB each", n, got)
		}
	}
	if got := macsLimit(dir, 2<<30); got != 1 {
		t.Errorf("a tiny disk: %d, and 0 is no limit", got)
	}
	if got := macsLimit(dir, 0); got != 0 {
		t.Errorf("a disk of unknown size: %d", got)
	}
}

// An installation from before the limit, or one more person with a Mac: what is
// there is not cut, or the Mac would erase its history to fit.
func TestMacsLimitIsNotBelowTheCopiesThereAre(t *testing.T) {
	dir := t.TempDir()
	const disk = 900 << 30
	for bundle, n := range map[string]int{"anna/a.sparsebundle": 300, "anna/b.backupbundle": 201, "boris/c.sparsebundle": 10} {
		bands := filepath.Join(dir, bundle, "bands")
		must(t, os.MkdirAll(bands, 0o700))
		for i := range n {
			at := filepath.Join(bands, strconv.FormatInt(int64(i), 16))
			must(t, os.WriteFile(at, nil, 0o600))
			must(t, os.Truncate(at, 1<<30)) // sparse
		}
	}
	if got := macsLimit(dir, disk); got != 501 {
		t.Errorf("501 GiB of copies, a limit of %d", got)
	}
	if got := macsLimit(dir, 4*disk); got != 900 {
		t.Errorf("a larger disk: %d", got)
	}
	// What a person puts there leads nowhere else.
	must(t, os.Mkdir(filepath.Join(dir, "boris/x"), 0o700))
	must(t, os.Symlink(filepath.Join(dir, "anna/a.sparsebundle/bands"), filepath.Join(dir, "boris/x/bands")))
	if got := copySize(filepath.Join(dir, "boris/x")); got != 0 {
		t.Errorf("through a link: %d", got)
	}
}

func TestMacsLimitIsInTheConfiguration(t *testing.T) {
	h, _ := oneDisk(t)
	h.Snapshots.Usage = func(string) (uint64, uint64, bool) { return 1, 1, true }
	must(t, h.RenderBoot(ctx))
	if b, err := os.ReadFile(h.Paths.SambaConf); err != nil || !strings.Contains(string(b), "fruit:time machine max size = ") {
		t.Errorf("%v\n%s", err, b)
	}
}

// Without the disk no Mac begins a copy on the system's part: it would stay there.
func TestNoCopiesOfMacsWithoutTheirDisk(t *testing.T) {
	h, _ := oneDisk(t)
	shared := func() bool {
		t.Helper()
		must(t, h.RenderBoot(ctx))
		b, err := os.ReadFile(h.Paths.SambaConf)
		must(t, err)
		return strings.Contains(string(b), "[TimeMachine]")
	}
	if shared() {
		t.Error("a Mac may write to the system's part")
	}
	if s, err := samba.LoadSettings(h.Paths.Settings); err != nil || !s.TimeMachine() {
		t.Error("the choice of the person is changed", err)
	}
	must(t, os.WriteFile(h.Paths.TimeMachine+"/anna/old", nil, 0o600))
	if !shared() {
		t.Error("copies that are there already are hidden")
	}
	must(t, os.Remove(h.Paths.TimeMachine+"/anna/old"))
	h.Snapshots.Usage = func(string) (uint64, uint64, bool) { return 900 << 30, 1, true }
	if !shared() {
		t.Error("no copies with the disk in place")
	}
}
