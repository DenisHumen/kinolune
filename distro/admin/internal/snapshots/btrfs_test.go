// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/btrfslab"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

type lab struct {
	*Manager
	now     time.Time
	synced  bool
	media   string
	notices map[string]notify.Notice
}

func newLab(t *testing.T, size string) *lab {
	t.Helper()
	b := btrfslab.New(t, size)
	l := &lab{now: t0, synced: true, media: b.Media, notices: map[string]notify.Notice{}}
	l.Manager = &Manager{Run: b, Paths: b.Paths, Dir: b.Dir + "/state", Now: func() time.Time { return l.now }, Synced: func() bool { return l.synced },
		Notices: Notices{Raise: func(n notify.Notice) { l.notices[n.Key] = n }, Resolve: func(k string) { delete(l.notices, k) }}}
	return l
}

func (l *lab) write(t *testing.T, name, text string) {
	t.Helper()
	p := filepath.Join(l.media, name)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(text), 0o640); err != nil {
		t.Fatal(err)
	}
}

func (l *lab) read(name string) string {
	b, err := os.ReadFile(filepath.Join(l.media, name))
	if err != nil {
		return "ERR " + err.Error()
	}
	return string(b)
}

func (l *lab) tick(t *testing.T) {
	t.Helper()
	if err := l.Tick(context.Background()); err != nil {
		t.Fatal(err)
	}
}

func TestSnapshotLifeOnBtrfs(t *testing.T) {
	l := newLab(t, "1G")
	ctx := context.Background()
	l.write(t, "docs/report.txt", "v1")
	_ = os.Chown(l.media+"/docs/report.txt", 1234, 1235)
	if err := syscall.Setxattr(l.media+"/docs/report.txt", "user.DosStream.x", []byte("stream"), 0); err != nil {
		t.Fatal(err)
	}
	l.tick(t)
	ts := l.times("tank", "media")
	if len(ts) != 1 {
		t.Fatalf("%v", ts)
	}
	id := ts[0].Format(Layout)
	// The version is in the share, read-only, and its folder cannot go.
	if b, err := os.ReadFile(l.media + "/.snapshots/" + id + "/docs/report.txt"); err != nil || string(b) != "v1" {
		t.Fatalf("%s %v", b, err)
	}
	if err := os.WriteFile(l.media+"/.snapshots/x", nil, 0o644); !errors.Is(err, syscall.EROFS) {
		t.Fatalf("writable: %v", err)
	}
	if err := os.Rename(l.media+"/.snapshots", l.media+"/gone"); err == nil {
		t.Fatal("the folder of versions was renamed")
	}

	// Nothing changed: no new version, a day later or not.
	l.now = l.now.AddDate(0, 0, 1)
	l.tick(t)
	if n := len(l.times("tank", "media")); n != 1 {
		t.Fatalf("%d after an idle day", n)
	}
	l.write(t, "docs/report.txt", "v2, longer")
	l.write(t, "new.txt", "new")
	l.now = l.now.AddDate(0, 0, 1)
	l.tick(t)
	if n := len(l.times("tank", "media")); n != 2 {
		t.Fatalf("%d after a change", n)
	}

	// Browse says what is different now.
	ls, err := l.Browse("tank", "media", id, "/docs")
	if err != nil || len(ls.Entries) != 1 || ls.Entries[0].Now != "changed" {
		t.Fatalf("%+v %v", ls, err)
	}
	if ls, _ := l.Browse("tank", "media", id, ""); len(ls.Entries) != 1 || !ls.Entries[0].Dir {
		t.Fatalf("root: %+v", ls)
	}
	if _, err := l.Browse("tank", "media", id, "../../../etc"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("outside: %v", err)
	}

	// Beside the new one, with owner, rights and streams.
	to, _, err := l.Restore(ctx, "tank", "media", id, "docs/report.txt", false)
	if err != nil || l.read(to) != "v1" || l.read("docs/report.txt") != "v2, longer" {
		t.Fatalf("%q %v", to, err)
	}
	fi, _ := os.Stat(filepath.Join(l.media, to))
	if st := fi.Sys().(*syscall.Stat_t); st.Uid != 1234 || st.Gid != 1235 || fi.Mode().Perm() != 0o640 {
		t.Fatalf("%v %v", st.Uid, fi.Mode())
	}
	buf := make([]byte, 20)
	if n, err := syscall.Getxattr(filepath.Join(l.media, to), "user.DosStream.x", buf); err != nil || string(buf[:n]) != "stream" {
		t.Fatalf("stream lost: %v", err)
	}
	// Deleted with its folder: back where it was.
	if err := os.RemoveAll(l.media + "/docs"); err != nil {
		t.Fatal(err)
	}
	if to, _, err = l.Restore(ctx, "tank", "media", id, "docs/report.txt", false); err != nil || to != "docs/report.txt" || l.read(to) != "v1" {
		t.Fatalf("%q %v", to, err)
	}
	if ls, _ := l.Browse("tank", "media", id, "docs"); ls.Entries[0].Now != "same" {
		t.Fatalf("a restored file is not the same: %+v", ls)
	}
	// In place: the state before is a version of its own.
	l.write(t, "docs/report.txt", "v3")
	before := len(l.times("tank", "media"))
	if _, _, err = l.Restore(ctx, "tank", "media", id, "docs", true); err != nil || l.read("docs/report.txt") != "v1" {
		t.Fatalf("%v", err)
	}
	now := l.times("tank", "media")
	b, _ := os.ReadFile(l.PathOf("tank", "media", now[0].Format(Layout)) + "/docs/report.txt")
	if len(now) != before+1 || string(b) != "v3" {
		t.Fatalf("state before lost: %d %q", len(now), b)
	}

	// The whole folder.
	saved, err := l.Rollback(ctx, "tank", "media", id)
	if err != nil {
		t.Fatal(err)
	}
	if l.read("docs/report.txt") != "v1" || !strings.HasPrefix(l.read("new.txt"), "ERR") {
		t.Fatal("not put back")
	}
	if b, _ := os.ReadFile(l.media + "/.snapshots/" + saved + "/new.txt"); string(b) != "new" {
		t.Fatal("the state before the rollback is not in the share")
	}
	if m, _ := filepath.Glob(l.Paths.Pools + "/tank/.media-old-*"); len(m) != 0 {
		t.Fatalf("left behind: %v", m)
	}
	l.write(t, "after.txt", "writable")
	if err := l.Delete(ctx, "tank", "media", saved); err != nil {
		t.Fatal(err)
	}
	if err := l.Delete(ctx, "tank", "media", "../media"); !errors.Is(err, ErrInvalid) {
		t.Fatalf("%v", err)
	}
}

// A link a user planted never leads a file of root's out of the pool.
func TestRestoreStaysInside(t *testing.T) {
	l := newLab(t, "512M")
	ctx := context.Background()
	l.write(t, "dir/a.txt", "old")
	id, err := l.Create(ctx, "tank", "media", true)
	if err != nil {
		t.Fatal(err)
	}
	out := t.TempDir()
	if err := os.RemoveAll(l.media + "/dir"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(out, l.media+"/dir"); err != nil {
		t.Fatal(err)
	}
	for _, replace := range []bool{false, true} {
		if to, _, err := l.Restore(ctx, "tank", "media", id, "dir/a.txt", replace); err == nil {
			t.Fatalf("restored to %q through a link", to)
		}
	}
	if es, _ := os.ReadDir(out); len(es) != 0 {
		t.Fatalf("written outside: %v", es)
	}
}

func (l *lab) fill(t *testing.T, name string, mib int) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(filepath.Join(l.media, name)), 0o755); err != nil {
		t.Fatal(err)
	}
	if out, err := exec.Command("dd", "if=/dev/urandom", "of="+filepath.Join(l.media, name), "bs=1M", "count="+strconv.Itoa(mib)).CombinedOutput(); err != nil {
		t.Fatalf("%s", out)
	}
}

func TestSpaceOnBtrfs(t *testing.T) {
	l := newLab(t, "2G")
	// Three films, each deleted after its version was made.
	for i := range 3 {
		l.fill(t, "film"+strconv.Itoa(i), 520)
		l.tick(t)
		if err := os.Remove(l.media + "/film" + strconv.Itoa(i)); err != nil {
			t.Fatal(err)
		}
		l.now = l.now.AddDate(0, 0, 1)
	}
	l.fill(t, "film3", 200)
	l.now = l.now.Add(-time.Hour)
	size, free, _ := storage.Usage(l.Paths.Pools + "/tank")
	t.Logf("used %.0f %%", used(size, free)*100)
	if used(size, free) < High {
		t.Fatal("the pool is not full enough for the test")
	}
	// All are within three days: nothing may go, the owner is told.
	l.tick(t)
	if n := len(l.times("tank", "media")); n != 4 {
		t.Fatalf("%d versions, protected ones were deleted", n)
	}
	if n, ok := l.notices["floor:tank"]; !ok || n.Level != notify.Critical {
		t.Fatalf("%v", l.notices)
	}
	// Two days on, the oldest are outside: only as many go as needed.
	l.now = l.now.AddDate(0, 0, 2)
	l.tick(t)
	left := l.times("tank", "media")
	size, free, _ = storage.Usage(l.Paths.Pools + "/tank")
	t.Logf("used %.0f %%, %d versions left", used(size, free)*100, len(left))
	if used(size, free) > Low || len(left) != 3 {
		t.Fatalf("%v", left)
	}
	if l.notices["pruned:tank"].Params["count"] != "1" {
		t.Fatalf("%v", l.notices)
	}
	if _, ok := l.notices["floor:tank"]; ok {
		t.Fatal("the floor notice stays")
	}
}

func TestMassChangeOnBtrfs(t *testing.T) {
	l := newLab(t, "1G")
	for i := range 30 {
		l.fill(t, fmt.Sprintf("photos/%02d.jpg", i), 5)
	}
	l.tick(t)
	// A renamed folder is no loss.
	if err := os.Rename(l.media+"/photos", l.media+"/pictures"); err != nil {
		t.Fatal(err)
	}
	l.now = l.now.AddDate(0, 0, 1)
	l.tick(t)
	if len(l.Load().Paused) != 0 {
		t.Fatalf("%+v", l.Load().Paused)
	}
	// Files rewritten under new names are.
	for i := range 25 {
		l.fill(t, fmt.Sprintf("pictures/%02d.jpg.locked", i), 5)
		if err := os.Remove(fmt.Sprintf("%s/pictures/%02d.jpg", l.media, i)); err != nil {
			t.Fatal(err)
		}
	}
	l.now = l.now.AddDate(0, 0, 1)
	l.tick(t)
	pa, ok := l.Load().Paused["tank"]
	if !ok || pa.Percent != 83 || pa.Files != 25 || l.notices["mass:tank"].Code != notify.CodeMassChange {
		t.Fatalf("%+v %v", pa, l.notices)
	}
	// Months later the good versions are still there.
	l.now = l.now.AddDate(0, 6, 0)
	l.write(t, "x", "x")
	l.tick(t)
	if n := len(l.times("tank", "media")); n != 4 {
		t.Fatalf("%d versions", n)
	}
	// "It was me": the cleaning goes on and does not stop at the same change.
	if err := l.Resume("tank"); err != nil {
		t.Fatal(err)
	}
	l.now = l.now.AddDate(0, 0, 1)
	l.write(t, "x", "xx")
	l.tick(t)
	if len(l.Load().Paused) != 0 || len(l.notices) != 0 {
		t.Fatalf("%+v %v", l.Load().Paused, l.notices)
	}
}

// A pool that lacks a disk is open for reading only (BUG-421): its versions can
// be looked at, the hourly run leaves it alone, and a change is refused.
func TestPoolForReadingOnly(t *testing.T) {
	l := newLab(t, "1G")
	ctx := context.Background()
	l.write(t, "a.txt", "v1")
	l.tick(t)
	id := l.times("tank", "media")[0].Format(Layout)
	btrfslab.Must(t, "mount", "-o", "remount,ro", l.pool("tank"))
	l.now = l.now.AddDate(0, 0, 2)
	l.tick(t)
	if ls, err := l.Browse("tank", "media", id, ""); err != nil || len(ls.Entries) != 1 {
		t.Fatalf("%+v %v", ls, err)
	}
	_, err1 := l.Create(ctx, "tank", "media", true)
	_, _, err2 := l.Restore(ctx, "tank", "media", id, "a.txt", true)
	_, err3 := l.Rollback(ctx, "tank", "media", id)
	for i, err := range []error{err1, err2, err3, l.Delete(ctx, "tank", "media", id)} {
		if !errors.Is(err, ErrBusy) {
			t.Errorf("%d: %v", i, err)
		}
	}
	if fs, _ := filepath.Glob(l.Manager.Dir + "/pending-*"); len(fs) != 0 {
		t.Errorf("%v", fs)
	}
}
