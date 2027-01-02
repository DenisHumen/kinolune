// SPDX-License-Identifier: MPL-2.0

package archive

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

const tb = uint64(1000_000_000_000)

func TestCompute(t *testing.T) {
	for _, c := range []struct {
		sizes    []uint64
		capacity uint64
		parity   int
		refuse   string
	}{
		{sizes: []uint64{4 * tb, 8 * tb, 3 * tb}, capacity: 7 * tb, parity: 1},
		{sizes: []uint64{4 * tb, 4 * tb}, capacity: 4 * tb, parity: 0},
		{sizes: []uint64{4 * tb}, refuse: RefuseFew},
		{sizes: make([]uint64, MaxDisks+2), refuse: RefuseMany},
	} {
		plan, err := Compute(c.sizes)
		refused := (*storage.RefusedError)(nil)
		if errors.As(err, &refused) != (c.refuse != "") || refused != nil && refused.Code != c.refuse {
			t.Errorf("%v: %v", c.sizes, err)
		}
		if err == nil && (plan.Capacity != c.capacity || plan.Parity != c.parity) {
			t.Errorf("%v: %+v", c.sizes, plan)
		}
	}
	if _, err := Compute([]uint64{4 * tb, 1000}); err == nil {
		t.Error("a tiny disk passes")
	}
}

func sample() Archive {
	return Archive{Name: "films", Disks: []Disk{
		{Slot: "d1", UUID: "11111111-1111-4111-8111-111111111111", Size: 3 * tb},
		{Slot: "d2", UUID: "22222222-2222-4222-8222-222222222222", Size: 2 * tb},
		{Slot: ParitySlot, UUID: "33333333-3333-4333-8333-333333333333", Size: 4 * tb},
	}}
}

func TestFiles(t *testing.T) {
	a := sample()
	conf := DefaultPaths.config(a)
	for _, want := range []string{
		"parity /var/srv/archive/films/parity/parity/snapraid.parity\n",
		"content /var/lib/kinolune-archive/films.content\n",
		"content /var/srv/archive/films/d2/snapraid.content\n",
		"data d1 /var/srv/archive/films/d1/files\n",
	} {
		if !strings.Contains(conf, want) {
			t.Errorf("no %q in\n%s", want, conf)
		}
	}
	if strings.Contains(conf, "content /var/srv/archive/films/parity") {
		t.Error("the list of files lies next to the parity")
	}
	unit := DefaultPaths.archiveUnit(a)
	for _, want := range []string{
		"What=var/srv/archive/films/d1/files:var/srv/archive/films/d2/files\n",
		"Where=/var/srv/media/films\n",
		"After=var-srv-archive-films-d1.mount var-srv-archive-films-d2.mount\n",
	} {
		if !strings.Contains(unit, want) {
			t.Errorf("no %q in\n%s", want, unit)
		}
	}
	// A dead disk takes only its own files away.
	if strings.Contains(unit, "Requires") || strings.Contains(unit, "What=/") {
		t.Error("the archive falls together with a disk")
	}
}

func TestValid(t *testing.T) {
	if !sample().valid() {
		t.Fatal("a good note is refused")
	}
	for name, spoil := range map[string]func(*Archive){
		"name":      func(a *Archive) { a.Name = "../x" },
		"slot":      func(a *Archive) { a.Disks[0].Slot = "d1\nExecStart=" },
		"uuid":      func(a *Archive) { a.Disks[0].UUID = "x/../../sda" },
		"twice":     func(a *Archive) { a.Disks[1].Slot = "d1" },
		"no parity": func(a *Archive) { a.Disks = a.Disks[:2] },
		"no files":  func(a *Archive) { a.Disks = a.Disks[2:] },
	} {
		a := sample()
		if spoil(&a); a.valid() {
			t.Errorf("%s: a bad note passes", name)
		}
	}
}

func TestTooMany(t *testing.T) {
	for _, c := range []struct {
		equal, gone int
		want        bool
	}{
		{equal: 1000, gone: 10}, {equal: 100, gone: 49}, {equal: 1000, gone: 200},
		{equal: 100, gone: 60, want: true}, {equal: 0, gone: 3, want: true}, {equal: 0, gone: 0},
	} {
		if got := tooMany(c.equal, c.gone); got != c.want {
			t.Errorf("%d there, %d gone: %v", c.equal, c.gone, got)
		}
	}
}

func TestLog(t *testing.T) {
	f := filepath.Join(t.TempDir(), "log")
	text := "version:15.0\ncommand:scrub\nrun:begin:0:960:960\nrun:pos:0:1:262144:0::::0::\nrun:pos:479:480:125829120:52::::1::\nsummary:error_io:0\nsummary:error_data:2\nsummary:exit:error\n"
	if err := os.WriteFile(f, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
	if cmd, p := progress(f); cmd != "scrub" || p != 0.52 {
		t.Errorf("progress: %q %v", cmd, p)
	}
	if s := summary(f); s["error_data"] != 2 || len(s) != 2 {
		t.Errorf("summary: %v", s)
	}
	if _, p := progress(f + "x"); p != -1 {
		t.Errorf("no log: %v", p)
	}
}

func TestADiskIsInTheArchiveOnce(t *testing.T) {
	const branches = "var/srv/archive/films/d1/files=RW:/var/srv/archive/films/d2/files=RO,2G:var/srv/archive/films/d4/files=RO"
	for slot, want := range map[string]string{
		"d1": "",
		"d2": "var/srv/archive/films/d1/files=RW:/var/srv/archive/films/d2/files=RW,2G:var/srv/archive/films/d4/files=RO",
		"d3": "+>/var/srv/archive/films/d3/files",
		"d4": "var/srv/archive/films/d1/files=RW:/var/srv/archive/films/d2/files=RO,2G:var/srv/archive/films/d4/files=RW",
	} {
		if got := withBranch(branches, "/var/srv/archive/films/"+slot+"/files"); got != want {
			t.Errorf("%s: %q, want %q", slot, got, want)
		}
	}
}

// With a storage the media folder is closed to the people, an archive is not.
func TestPeopleWriteInTheArchive(t *testing.T) {
	media, dir := t.TempDir(), t.TempDir()
	if err := os.Chmod(media, 0o755); err != nil {
		t.Fatal(err)
	}
	sub := filepath.Join(dir, "Show")
	if err := os.Mkdir(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	m := &Manager{Run: quiet{}, Paths: Paths{Media: media}}
	open := func(at string) {
		t.Helper()
		if st, err := os.Stat(at); err != nil || st.Mode().Perm() != 0o775 || st.Mode()&os.ModeSetgid == 0 {
			t.Errorf("%s: %v %v", at, st.Mode(), err)
		}
	}
	if err := m.likeMedia(dir); err != nil {
		t.Fatal(err)
	}
	open(dir)
	if err := m.own(t.Context(), dir); err != nil {
		t.Fatal(err)
	}
	open(dir)
	open(sub)
}

type quiet struct{}

func (quiet) Run(context.Context, string, string, ...string) (string, error) { return "", nil }
