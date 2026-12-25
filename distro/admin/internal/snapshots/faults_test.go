// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/btrfslab"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

func (l *lab) photo(name string) string { return l.Paths.Pools + "/tank/photos/" + name }

// sparse files count by their size and take no space.
func (l *lab) sparse(t *testing.T, name string, size int64) {
	t.Helper()
	if err := os.WriteFile(l.photo(name), nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Truncate(l.photo(name), size); err != nil {
		t.Fatal(err)
	}
}

// Files encrypted at any hour of the day, silence after: it is noticed by
// the next hourly run, and a year of cleaning takes no good version.
func TestAttackAtAnyHour(t *testing.T) {
	l := newLab(t, "1G")
	day := time.Date(2026, 12, 20, 0, 5, 0, 0, time.Local)
	for h := range 24 {
		l.now = day.AddDate(0, 0, h*400)
		for i := range 40 {
			l.sparse(t, fmt.Sprintf("%02d.jpg", i), 5<<20)
		}
		for range h + 1 {
			l.tick(t)
			l.now = l.now.Add(time.Hour)
		}
		if len(l.Load().Paused) != 0 {
			t.Fatalf("attack before %d:00: paused before it", h+1)
		}
		good := l.times("tank", "photos")[0]
		for i := range 40 {
			l.sparse(t, fmt.Sprintf("%02d.jpg.locked", i), 5<<20)
			if err := os.Remove(l.photo(fmt.Sprintf("%02d.jpg", i))); err != nil {
				t.Fatal(err)
			}
		}
		l.tick(t)
		pa, ok := l.Load().Paused["tank"]
		if !ok || pa.Percent < 99 || pa.Files != 40 || l.notices["mass:tank"].Code != notify.CodeMassChange {
			t.Fatalf("attack before %s not noticed: %+v", l.now.Format("15:04"), pa)
		}
		l.now = l.now.AddDate(1, 0, 0)
		l.tick(t)
		if _, err := os.Stat(l.PathOf("tank", "photos", good.Format(Layout)) + "/39.jpg"); err != nil {
			t.Fatal("the good version is gone")
		}
		// Everything as before, for the next hour of the day.
		for _, x := range l.times("tank", "photos") {
			if err := l.Delete(context.Background(), "tank", "photos", x.Format(Layout)); err != nil {
				t.Fatal(err)
			}
		}
		btrfslab.Must(t, "sh", "-c", "rm -f "+l.photo("*"))
		if err := l.Resume("tank"); err != nil {
			t.Fatal(err)
		}
	}
}

// A slow attack, a few files an hour, adds up to a day's change.
func TestSlowAttack(t *testing.T) {
	l := newLab(t, "1G")
	for i := range 100 {
		l.sparse(t, fmt.Sprintf("%03d.jpg", i), 5<<20)
	}
	l.tick(t)
	for h := range 24 {
		l.now = l.now.Add(time.Hour)
		for i := range 2 {
			if err := os.Remove(l.photo(fmt.Sprintf("%03d.jpg", h*2+i))); err != nil {
				t.Fatal(err)
			}
		}
		l.tick(t)
		if _, ok := l.Load().Paused["tank"]; ok {
			if h != 9 {
				t.Fatalf("after %d hours", h+1)
			}
			return
		}
	}
	t.Fatal("not noticed")
}

// The owner accepted a change while the clock was two years ahead: after it
// is right again, the next attack is noticed all the same.
func TestAcceptedInTheFuture(t *testing.T) {
	l := newLab(t, "1G")
	real := l.now
	l.now = real.AddDate(2, 0, 0)
	if err := l.Resume("tank"); err != nil {
		t.Fatal(err)
	}
	l.now = real
	for i := range 40 {
		l.sparse(t, fmt.Sprintf("%02d.jpg", i), 5<<20)
	}
	l.tick(t)
	btrfslab.Must(t, "sh", "-c", "rm -f "+l.photo("*"))
	l.now = l.now.Add(time.Hour)
	l.tick(t)
	if _, ok := l.Load().Paused["tank"]; !ok {
		t.Fatal("not noticed")
	}
}

func TestStuckInTheFuture(t *testing.T) {
	s := Settings{Stuck: map[string]Stuck{"a": {At: t0, Level: 2}, "b": {At: t0.AddDate(2, 0, 0), Level: 2}}}
	if a, b := s.stuck("a", t0.Add(time.Hour)), s.stuck("b", t0.Add(time.Hour)); a != 2 || b != 0 {
		t.Fatalf("%d %d", a, b)
	}
}

// Films of today fill the pool: the versions, which hold nothing, stay, and
// the owner hears why. Then a deleted film held by versions goes alone.
func TestFullOfLiveFiles(t *testing.T) {
	l := newLab(t, "2G")
	for i := range 30 {
		if err := os.WriteFile(l.photo("note.txt"), fmt.Appendf(nil, "day %d", i), 0o644); err != nil {
			t.Fatal(err)
		}
		l.tick(t)
		l.now = l.now.AddDate(0, 0, 1)
	}
	was := len(l.times("tank", "photos"))
	l.fill(t, "film", 1560)
	l.tick(t)
	size, free, _ := storage.Usage(l.Paths.Pools + "/tank")
	t.Logf("used %.1f %%, %d versions of photos", used(size, free)*100, was)
	if used(size, free) < High {
		t.Fatal("not full enough for the test")
	}
	n := l.notices["floor:tank"]
	if got := len(l.times("tank", "photos")); got < was || n.Code != notify.CodePoolFullOfFiles || n.Level != notify.Warning {
		t.Fatalf("%d versions of %d, notice %+v", got, was, n)
	}
	// Now the film is deleted and only versions hold it.
	if err := os.Remove(l.media + "/film"); err != nil {
		t.Fatal(err)
	}
	for range 5 {
		l.now = l.now.AddDate(0, 0, 1)
		l.write(t, "x", l.now.String())
		l.tick(t)
	}
	size, free, _ = storage.Usage(l.Paths.Pools + "/tank")
	t.Logf("used %.1f %%", used(size, free)*100)
	if got := len(l.times("tank", "photos")); got < was || used(size, free) > Low || l.notices["pruned:tank"].Params["count"] == "" {
		t.Fatalf("%d versions of %d, used %.2f, %v", got, was, used(size, free), l.notices)
	}
	if _, ok := l.notices["floor:tank"]; ok {
		t.Fatal("the notice stays")
	}
}

// Blocks shared by a file rewritten in place: the estimate is wrong once,
// and is not believed again.
func TestSharedBlocks(t *testing.T) {
	l := newLab(t, "2G")
	l.fill(t, "machine.img", 1570)
	touch := func(i int) {
		f, err := os.OpenFile(l.media+"/machine.img", os.O_WRONLY, 0)
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		if _, err := f.WriteAt([]byte("changed"), int64(i)*4096); err != nil {
			t.Fatal(err)
		}
	}
	// Ten days, an accepted change each.
	for i := range 10 {
		touch(i)
		if _, err := l.Create(context.Background(), "tank", "media", true); err != nil {
			t.Fatal(err)
		}
		l.now = l.now.AddDate(0, 0, 1)
	}
	was := len(l.times("tank", "media"))
	s := l.Load()
	// Weeks and days enough that the policy itself deletes nothing.
	s.Policies["tank/media"] = Policy{Enabled: true, Daily: 90, Protect: 3}
	if err := l.save(s); err != nil {
		t.Fatal(err)
	}
	m := *l.Manager
	m.Usage = func(d string) (uint64, uint64, bool) {
		size, free, ok := storage.Usage(d)
		return size, min(free, size/50), ok // 98 %: versions have to go if they help
	}
	for range 5 {
		if _, err := m.clean(context.Background(), "tank"); err != nil {
			t.Fatal(err)
		}
		l.now = l.now.Add(7 * time.Hour)
	}
	if got := len(l.times("tank", "media")); got != was-1 {
		t.Fatalf("%d versions of %d", got, was)
	}
}

// What is written while a folder is replaced is not lost: it is live, or in
// a version, or beside.
func TestReplaceUnderWrites(t *testing.T) {
	l := newLab(t, "2G")
	ctx := context.Background()
	for i := range 8000 {
		l.write(t, fmt.Sprintf("docs/%02d/%04d.txt", i%50, i), "first")
	}
	id, err := l.Create(ctx, "tank", "media", true)
	if err != nil {
		t.Fatal(err)
	}
	stop := make(chan struct{})
	var wrote []string
	var wg sync.WaitGroup
	wg.Go(func() {
		for i := 0; ; i++ {
			select {
			case <-stop:
				return
			default:
			}
			n := fmt.Sprintf("%02d/new-%06d.txt", i%50, i)
			if os.WriteFile(l.media+"/docs/"+n, []byte(n), 0o644) == nil {
				wrote = append(wrote, n)
			}
			time.Sleep(200 * time.Microsecond)
		}
	})
	time.Sleep(300 * time.Millisecond)
	start := time.Now()
	to, kept, err := l.Restore(ctx, "tank", "media", id, "docs", true)
	took := time.Since(start)
	time.Sleep(100 * time.Millisecond)
	close(stop)
	wg.Wait()
	if err != nil || to != "docs" {
		t.Fatalf("%q %v", to, err)
	}
	ts := l.times("tank", "media")
	saved := l.PathOf("tank", "media", ts[0].Format(Layout))
	count := map[string]int{}
	for _, n := range wrote {
		where := "nowhere"
		for name, dir := range map[string]string{"live": l.media + "/docs/", "version": saved + "/docs/", "beside": l.media + "/" + kept + "/"} {
			if b, err := os.ReadFile(dir + n); err == nil && string(b) == n {
				where = name
			}
		}
		count[where]++
	}
	t.Logf("took %v, %d files written meanwhile: %v, kept %q", took, len(wrote), count, kept)
	if count["nowhere"] != 0 || count["version"] == 0 || count["live"] == 0 {
		t.Fatal("files are lost, or the test wrote none in time")
	}
	if kept != "" {
		// Only what is nowhere else.
		if _, err := os.Stat(l.media + "/" + kept + "/00/0000.txt"); err == nil {
			t.Fatal("the whole old folder is kept")
		}
	}
	l.clean0(t)
}

// clean0: nothing half done is left.
func (l *lab) clean0(t *testing.T) {
	t.Helper()
	out := btrfslab.Must(t, "find", l.Paths.Pools+"/tank", l.Dir, "-path", "*/snapshots/*", "-prune", "-o",
		"(", "-name", tempPrefix+"*", "-o", "-name", ".*-new-*", "-o", "-name", "pending-*", ")", "-print")
	if out != "" {
		t.Fatalf("left behind: %s", out)
	}
}

type tornRunner struct {
	storage.Runner
	tear func(name string, args []string) bool
}

var errPower = errors.New("power")

func (r tornRunner) Run(ctx context.Context, in, name string, args ...string) (string, error) {
	if r.tear(name, args) {
		panic(errPower)
	}
	return r.Runner.Run(ctx, in, name, args...)
}

// The power goes at each command of a restore: after the next hourly run the
// folder is there, whole, old or new, and nothing hidden is left.
func TestPowerCutInRestore(t *testing.T) {
	for _, kind := range []string{"file", "photos", "media"} {
		for cut, over := 1, false; !over; cut++ {
			t.Run(fmt.Sprintf("%s %d", kind, cut), func(t *testing.T) {
				defer func() { over = over || t.Failed() || t.Skipped() }()
				over = powerCut(t, kind, cut)
			})
		}
	}
}

func powerCut(t *testing.T, kind string, cut int) (over bool) {
	ctx := context.Background()
	l := newLab(t, "512M")
	if err := l.Ensure(ctx, "tank"); err != nil {
		t.Fatal(err)
	}
	sv, dir := "photos", l.photo("docs")
	if kind == "media" {
		sv, dir = "media", l.media+"/docs"
	}
	put := func(text string) {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(dir+"/a", []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	put("old")
	id, err := l.Create(ctx, "tank", sv, true)
	if err != nil {
		t.Fatal(err)
	}
	put("now")
	real, n, torn := l.Run, 0, false
	l.Run = tornRunner{real, func(name string, args []string) bool { n++; return false }}
	// A power cut runs no deferred calls either: those that ask for
	// commands are cut too.
	func() {
		defer func() { torn = recover() != nil }()
		tr := l.Run.(tornRunner)
		tr.tear = func(string, []string) bool { n++; return n >= cut }
		l.Run = tr
		if kind == "file" {
			_, _, err = l.Restore(ctx, "tank", sv, id, "docs", true)
		} else {
			_, err = l.Rollback(ctx, "tank", sv, id)
		}
	}()
	l.Run = real
	if !torn {
		if err != nil {
			t.Fatal(err)
		}
		t.Logf("%s: %d commands", kind, cut-1)
		if cut < 3 {
			t.Fatal("nothing was cut")
		}
		return true
	}
	// The boot mounts the media folder again.
	if kind == "media" {
		_, _ = l.Run.Run(ctx, "", "umount", "-R", l.media)
		btrfslab.Must(t, "mount", "-o", "subvol=media", strings.TrimSpace(strings.Split(btrfslab.Must(t, "findmnt", "-no", "SOURCE", l.Paths.Pools+"/tank"), "[")[0]), l.media)
	}
	l.now = l.now.Add(time.Hour)
	l.tick(t)
	b, err := os.ReadFile(l.Paths.Pools + "/tank/" + sv + "/docs/a")
	if err != nil || string(b) != "old" && string(b) != "now" {
		t.Fatalf("%s, cut at command %d: %q %v", kind, cut, b, err)
	}
	found := string(b) == "now"
	for _, x := range l.times("tank", sv) {
		b, _ := os.ReadFile(l.PathOf("tank", sv, x.Format(Layout)) + "/docs/a")
		found = found || string(b) == "now"
	}
	if !found {
		t.Fatalf("%s, cut at command %d: the state before is lost", kind, cut)
	}
	l.clean0(t)
	return false
}

// The swap of a file was done and the power went before the old one was put
// in order: what the version has goes, what is new stays beside.
func TestCutAfterSwap(t *testing.T) {
	l := newLab(t, "512M")
	l.write(t, "docs/a", "in the version")
	l.write(t, "docs/b", "in the version")
	saved, err := l.Create(context.Background(), "tank", "media", true)
	if err != nil {
		t.Fatal(err)
	}
	l.write(t, "docs/b", "written later")
	if err := os.Rename(l.media+"/docs", l.media+"/"+tempPrefix+"1"); err != nil {
		t.Fatal(err)
	}
	l.write(t, "docs/a", "restored")
	p := &pending{Kind: "file", Pool: "tank", Sub: "media", Tmp: tempPrefix + "1", Fresh: "1", Path: "docs", Saved: saved}
	if err := l.begin(p); err != nil {
		t.Fatal(err)
	}
	l.now = l.now.Add(time.Hour)
	l.tick(t)
	kept, _ := filepath.Glob(l.media + "/docs (kept *)/*")
	if len(kept) != 1 || filepath.Base(kept[0]) != "b" || l.read("docs/a") != "restored" {
		t.Fatalf("%v", kept)
	}
	l.clean0(t)
}

// A version dated years ahead does not make one every hour, is not lost and
// is not protected until then.
func TestVersionFromTheFuture(t *testing.T) {
	l := newLab(t, "512M")
	real := l.now
	l.now = real.AddDate(2, 0, 0)
	l.write(t, "a", "clock ahead")
	l.tick(t)
	l.now = real
	for h := range 48 {
		l.write(t, "a", fmt.Sprint(h))
		l.tick(t)
		l.now = l.now.Add(time.Hour)
	}
	ts := l.times("tank", "media")
	if len(ts) != 3 || ts[0].After(l.now) {
		t.Fatalf("%v", ts)
	}
	b, _ := os.ReadFile(l.PathOf("tank", "media", ts[2].Format(Layout)) + "/a")
	if string(b) != "clock ahead" {
		t.Fatalf("%q", b)
	}
}

// A NAS without the Internet whose date jumps: the owner is asked, nothing is
// deleted; "save a version now" is the answer.
func TestClock(t *testing.T) {
	var notes []string
	now, synced := t0, false
	m := &Manager{Dir: t.TempDir(), Now: func() time.Time { return now }, Synced: func() bool { return synced },
		Notices: Notices{Raise: func(n notify.Notice) { notes = append(notes, n.Code) }, Resolve: func(string) { notes = nil }}}
	ctx := context.Background()
	is := func(want bool, what string) {
		t.Helper()
		if got := m.ClockOK(ctx); got != want || (len(notes) == 0) != want {
			t.Fatalf("%s: %v %v", what, got, notes)
		}
	}
	is(true, "the first run")
	now = t0.AddDate(0, 1, 0)
	is(true, "off for a month")
	now = t0.AddDate(3, 0, 0)
	is(false, "three years ahead")
	is(false, "still")
	now = t0.AddDate(-10, 0, 0)
	is(false, "a dead battery")
	now = t0.AddDate(3, 0, 0)
	synced = true
	is(true, "the network says so")
	synced = false
	now = t0
	is(false, "back again")
	if err := m.AcceptClock(); err != nil {
		t.Fatal(err)
	}
	is(true, "the owner said so")
}

func TestLockHasALimit(t *testing.T) {
	m := &Manager{Paths: storage.Paths{Work: t.TempDir()}}
	held, free := make(chan struct{}), make(chan struct{})
	go func() {
		_ = m.Locked(context.Background(), func() error { close(held); <-free; return nil })
	}()
	<-held
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()
	start := time.Now()
	if err := m.Locked(ctx, func() error { return nil }); !errors.Is(err, ErrBusy) || time.Since(start) > time.Second {
		t.Fatalf("%v after %v", err, time.Since(start))
	}
	close(free)
	if err := m.Locked(context.Background(), func() error { return nil }); err != nil {
		t.Fatal(err)
	}
}
