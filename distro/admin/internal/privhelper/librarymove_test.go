// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// libraryHelper: a library "Films" on tank with two films and the trash.
func libraryHelper(t *testing.T) (h *Helper, r *fakeRunner, free map[string]uint64, old, dst string) {
	t.Helper()
	h, r, free = folderHelper(t)
	old, dst = filepath.Join(h.Storage.Media, "tank/Films"), filepath.Join(h.Storage.Media, "new")
	must(t, os.MkdirAll(old+"/Heat (1995)", 0o750))
	must(t, os.MkdirAll(old+"/empty", 0o755))
	must(t, os.MkdirAll(dst, 0o755))
	must(t, os.WriteFile(old+"/Heat (1995)/heat.mkv", []byte("film one"), 0o640))
	must(t, os.Chtimes(old+"/Heat (1995)/heat.mkv", time.Time{}, time.Unix(1_000_000, 123_456_789)))
	must(t, os.WriteFile(old+"/alien.mkv", []byte("film two"), 0o640))
	must(t, os.Symlink("alien.mkv", old+"/link.mkv"))
	return h, r, free, old, dst
}

func libraryMove(t *testing.T, h *Helper, op string, m LibraryMove) *LibraryMove {
	t.Helper()
	resp, err := h.Handle(ctx, Request{Op: op, Library: &m})
	must(t, err)
	return resp.LibraryMove
}

var films = LibraryMove{Library: 7, Title: "Films", By: "anna", From: "tank/Films", Pool: "new"}

func TestLibraryMove(t *testing.T) {
	h, r, _, old, dst := libraryHelper(t)
	must(t, os.Mkdir(dst+"/Films", 0o755)) // another folder of that name
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	if m.Phase != PhaseCopying || !strings.Contains(strings.Join(r.argvs(), "\n"), "move-library "+m.ID) {
		t.Fatalf("%+v %q", m, r.argvs())
	}
	if _, err := h.Handle(ctx, Request{Op: OpLibraryMoveStart, Library: &films}); code(err) != CodeConflict {
		t.Fatal("two at once:", err)
	}
	if _, err := h.Handle(ctx, Request{Op: OpLibraryMoveSwitched, Library: m}); code(err) != CodeConflict {
		t.Fatal("switched before it is whole:", err)
	}
	must(t, h.MoveLibrary(ctx, m.ID))
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	if m.Phase != PhaseCopied || m.To != "new/Films-2" || m.Library != 7 || m.By != "anna" {
		t.Fatalf("%+v", m)
	}
	// Until the media server knows, the old files are the library.
	if text(t, old+"/alien.mkv") != "film two" || text(t, dst+"/Films-2/Heat (1995)/heat.mkv") != "film one" {
		t.Fatal("content")
	}
	if fi, _ := os.Stat(dst + "/Films-2/Heat (1995)/heat.mkv"); !fi.ModTime().Equal(time.Unix(1_000_000, 123_456_789)) {
		t.Fatal("another time, the server would read the film again:", fi.ModTime())
	}
	if to, _ := os.Readlink(dst + "/Films-2/link.mkv"); to != "alien.mkv" {
		t.Fatal(to)
	}

	// Meanwhile: a film is added and two are replaced in the old place, one is
	// deleted and two replaced in the new one.
	must(t, os.WriteFile(old+"/late-cut.mkv", []byte("directors cut"), 0o640))
	must(t, os.WriteFile(dst+"/Films-2/late-cut.mkv", []byte("cinema cut"), 0o640))
	must(t, os.MkdirAll(old+"/new/one", 0o755))
	must(t, os.WriteFile(old+"/new/one/late.mkv", []byte("late"), 0o640))
	must(t, os.WriteFile(old+"/alien.mkv", []byte("a better copy"), 0o640))
	must(t, os.Remove(dst+"/Films-2/link.mkv"))
	must(t, os.WriteFile(dst+"/Films-2/Heat (1995)/heat.mkv", []byte("remastered"), 0o640))
	// The link and the film in the old folder are older than the last look.
	m.Checked = time.Now().Add(-time.Minute)
	must(t, h.saveLibraryMove(*m))
	age := func(name string) bool {
		fi, err := os.Lstat(old + name)
		must(t, err)
		return changedSince(fi, m.Checked)
	}
	if !age("/alien.mkv") {
		t.Fatal("a new file counts as old")
	}
	libraryMove(t, h, OpLibraryMoveSwitched, *m)
	must(t, h.MoveLibrary(ctx, m.ID))
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	if m.Phase != PhaseDone || text(t, dst+"/Films-2/new/one/late.mkv") != "late" {
		t.Fatalf("%+v", m)
	}
	// Two files differ and neither is thrown away. Where the new place has only
	// what was copied before, it gets the newer one (BUG-921). Heat is the other one left.
	if text(t, old+"/late-cut.mkv") != "directors cut" || text(t, dst+"/Films-2/late-cut.mkv") != "cinema cut" || m.Left != 2 || text(t, dst+"/Films-2/alien.mkv") != "a better copy" {
		t.Fatalf("%+v", m)
	}
	if text(t, dst+"/Films-2/Heat (1995)/heat.mkv") != "remastered" {
		t.Fatal("the new place was overwritten")
	}
	if libraryMove(t, h, OpLibraryMoveStop, *m) != nil || libraryMove(t, h, OpLibraryMove, LibraryMove{}) != nil {
		t.Fatal("the result stays")
	}
}

// What was deleted or changed in the new place stays so, and the old files go.
func TestLibraryMoveLeavesNothing(t *testing.T) {
	h, _, _, old, dst := libraryHelper(t)
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	must(t, h.MoveLibrary(ctx, m.ID))
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	must(t, os.Remove(dst+"/Films/alien.mkv"))
	must(t, os.WriteFile(dst+"/Films/Heat (1995)/heat.mkv", []byte("remastered"), 0o640))
	m.Checked = time.Now().Add(time.Hour) // the old files are older than the last look
	must(t, h.saveLibraryMove(*m))
	libraryMove(t, h, OpLibraryMoveSwitched, *m)
	must(t, h.MoveLibrary(ctx, m.ID))
	if _, err := os.Lstat(old); !os.IsNotExist(err) {
		t.Fatal("the old folder stayed:", err)
	}
	if _, err := os.Lstat(dst + "/Films/alien.mkv"); !os.IsNotExist(err) || text(t, dst+"/Films/Heat (1995)/heat.mkv") != "remastered" {
		t.Fatal("came back:", err)
	}
	if m = libraryMove(t, h, OpLibraryMove, LibraryMove{}); m.Phase != PhaseDone || m.Left != 0 {
		t.Fatalf("%+v", m)
	}
}

// A folder that came into the old place by a rename after the last look: its
// files are older than that look and were never copied (BUG-921).
func TestLibraryMoveTakesAFolderRenamedInLate(t *testing.T) {
	h, _, _, old, dst := libraryHelper(t)
	side := filepath.Dir(old) + "/downloads/Dark"
	must(t, os.MkdirAll(side+"/Season 1", 0o755))
	must(t, os.WriteFile(side+"/Season 1/e1.mkv", []byte("the only copy"), 0o640))
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	time.Sleep(2100 * time.Millisecond) // the files are older than the look, as in life
	must(t, h.MoveLibrary(ctx, m.ID))
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	must(t, os.Rename(side, old+"/Dark"))
	libraryMove(t, h, OpLibraryMoveSwitched, *m)
	must(t, h.MoveLibrary(ctx, m.ID))
	if got, err := os.ReadFile(dst + "/Films/Dark/Season 1/e1.mkv"); err != nil || string(got) != "the only copy" {
		t.Fatal("lost:", string(got), err)
	}
	if _, err := os.Lstat(old); !os.IsNotExist(err) {
		t.Fatal("the old folder stayed:", err)
	}
}

// A file that somebody is writing when the old folder is cleaned: half of it
// must not be taken for the whole (BUG-921).
func TestLibraryMoveWaitsForWhoWrites(t *testing.T) {
	h, _, _, old, dst := libraryHelper(t)
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	must(t, h.MoveLibrary(ctx, m.ID))
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	w, err := os.Create(old + "/late.mkv")
	must(t, err)
	defer w.Close()
	_, err = w.WriteString("first half, ")
	must(t, err)
	libraryMove(t, h, OpLibraryMoveSwitched, *m)
	_ = h.MoveLibrary(ctx, m.ID)
	_, err = w.WriteString("second half")
	must(t, err)
	must(t, w.Close())
	must(t, h.MoveLibrary(ctx, m.ID)) // the hourly run
	if got, err := os.ReadFile(dst + "/Films/late.mkv"); err != nil || string(got) != "first half, second half" {
		t.Fatalf("%q %v", got, err)
	}
	if m = libraryMove(t, h, OpLibraryMove, LibraryMove{}); m.Phase != PhaseDone || m.Left != 0 {
		t.Fatalf("%+v", m)
	}
}

// A download that pauses: the copy is the same at this moment, and the program
// still has the old file open. What it writes next must have a file (BUG-921).
func TestLibraryMoveLeavesAFileThatIsOpen(t *testing.T) {
	h, _, _, old, dst := libraryHelper(t)
	w, err := os.OpenFile(old+"/alien.mkv", os.O_WRONLY|os.O_APPEND, 0)
	must(t, err)
	defer w.Close()
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	must(t, h.MoveLibrary(ctx, m.ID))
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	libraryMove(t, h, OpLibraryMoveSwitched, *m)
	_ = h.MoveLibrary(ctx, m.ID)
	_, err = w.WriteString(", the end")
	must(t, err)
	must(t, w.Close())
	must(t, h.MoveLibrary(ctx, m.ID)) // the hourly run
	if got, err := os.ReadFile(dst + "/Films/alien.mkv"); err != nil || string(got) != "film two, the end" {
		t.Fatalf("%q %v", got, err)
	}
	if m = libraryMove(t, h, OpLibraryMove, LibraryMove{}); m.Phase != PhaseDone || m.Left != 0 {
		t.Fatalf("%+v", m)
	}
}

// It was copied late, and somebody writes again before the old one goes.
func TestLibraryMoveLateFileGrowsAgain(t *testing.T) {
	h, _, _, old, dst := libraryHelper(t)
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	must(t, h.MoveLibrary(ctx, m.ID))
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	must(t, os.WriteFile(old+"/late.mkv", []byte("first half, "), 0o640))
	libraryMove(t, h, OpLibraryMoveSwitched, *m)
	at := h.Run
	h.Run = runnerFunc(func(ctx context.Context, in, name string, args ...string) (string, error) {
		if _, err := os.Lstat(dst + "/Films/late.mkv"); err == nil && name == "btrfs" {
			must(t, os.WriteFile(old+"/late.mkv", []byte("first half, second half"), 0o640))
		}
		return at.Run(ctx, in, name, args...)
	})
	if h.MoveLibrary(ctx, m.ID) == nil {
		t.Error("says that it is done")
	}
	h.Run = at
	must(t, h.MoveLibrary(ctx, m.ID)) // the hourly run
	if got := text(t, dst+"/Films/late.mkv"); got != "first half, second half" {
		t.Error(got)
	}
	if m = libraryMove(t, h, OpLibraryMove, LibraryMove{}); m.Phase != PhaseDone || m.Left != 0 {
		t.Fatalf("%+v", m)
	}
}

// A whole pool is a library: its folder is a mount, the trash stays on the disk.
func TestLibraryMoveOfAPool(t *testing.T) {
	h, _, _, old, dst := libraryHelper(t)
	tank := filepath.Dir(old)
	must(t, os.MkdirAll(tank+"/.kinolune-trash/x", 0o700))
	must(t, os.MkdirAll(tank+"/.snapshots/2026/Films", 0o700))
	all := films
	all.From = "tank"
	m := libraryMove(t, h, OpLibraryMoveStart, all)
	must(t, h.MoveLibrary(ctx, m.ID))
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	libraryMove(t, h, OpLibraryMoveSwitched, *m)
	must(t, h.MoveLibrary(ctx, m.ID))
	if text(t, dst+"/tank/Films/alien.mkv") != "film two" {
		t.Fatal("content")
	}
	if left, _ := os.ReadDir(tank); len(left) != 2 || left[0].Name() != ".kinolune-trash" || left[1].Name() != ".snapshots" {
		t.Fatal(left)
	}
	if there, _ := os.ReadDir(dst + "/tank"); len(there) != 1 {
		t.Fatal(there)
	}
}

func TestLibraryMoveRefused(t *testing.T) {
	h, _, free, old, dst := libraryHelper(t)
	for _, bad := range []struct {
		from, pool, code string
	}{
		{".", "new", CodeBadRequest}, {"../etc", "new", CodeBadRequest}, {"/etc", "new", CodeBadRequest},
		{"tank/.kinolune-trash", "new", CodeBadRequest}, {"tank/Films", "tank", CodeBadRequest},
		{"tank/None", "new", CodeNotFound}, {"tank/Films", "other", CodeNotFound}, {"tank/Films", "../new", CodeNotFound},
	} {
		_, err := h.Handle(ctx, Request{Op: OpLibraryMoveStart, Library: &LibraryMove{Library: 7, From: bad.from, Pool: bad.pool}})
		if code(err) != bad.code {
			t.Errorf("%+v: %v", bad, err)
		}
	}
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	free["new"] = 1 << 20
	if err := h.MoveLibrary(ctx, m.ID); err == nil {
		t.Fatal("there is no room")
	}
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	if left, _ := os.ReadDir(dst); m.Phase != PhaseFailed || m.Error != "no_room" || len(left) != 0 || text(t, old+"/alien.mkv") != "film two" {
		t.Fatalf("%+v %v", m, left)
	}
}

// Given up after the copying, by a person or because the media server refuses.
func TestLibraryMoveStop(t *testing.T) {
	for _, why := range []string{"", "refused"} {
		h, r, _, old, dst := libraryHelper(t)
		m := libraryMove(t, h, OpLibraryMoveStart, films)
		must(t, h.MoveLibrary(ctx, m.ID))
		m.Error = why
		got := libraryMove(t, h, OpLibraryMoveStop, *m)
		if (why == "") != (got == nil) || got != nil && (got.Phase != PhaseFailed || got.Error != why) {
			t.Fatalf("%q: %+v", why, got)
		}
		r.out["systemctl show"] = "inactive\n"
		h.TidyFolders(ctx)
		if left, _ := os.ReadDir(dst); len(left) != 0 || text(t, old+"/alien.mkv") != "film two" {
			t.Fatal(why, left)
		}
	}
}

func TestLibraryMoveGoesOn(t *testing.T) {
	h, r, _, old, dst := libraryHelper(t)
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	for _, pool := range []string{"tank", "new"} {
		if err := h.libraryHolds(pool); code(err) != CodeConflict {
			t.Fatal("a pool may go in the middle of it:", err)
		}
	}
	must(t, h.libraryHolds("third"))
	// Half a copy: one film is whole, one is not, one was deleted meanwhile.
	tmp := dst + "/" + movingPrefix + m.ID
	must(t, os.MkdirAll(tmp+"/Heat (1995)", 0o700))
	must(t, os.WriteFile(tmp+"/Heat (1995)/heat.mkv", []byte("WHOLE ON"), 0o640))
	must(t, os.Chtimes(tmp+"/Heat (1995)/heat.mkv", time.Time{}, time.Unix(1_000_000, 123_456_789)))
	must(t, os.WriteFile(tmp+"/alien.mkv", []byte("fil"), 0o640))
	must(t, os.WriteFile(tmp+"/gone.mkv", nil, 0o640))
	r.reset()
	r.out["systemctl show"] = "inactive\n"
	h.TidyFolders(ctx)
	if !strings.Contains(strings.Join(r.argvs(), "\n"), "move-library "+m.ID) {
		t.Fatal(r.argvs())
	}
	must(t, h.MoveLibrary(ctx, m.ID))
	if text(t, dst+"/Films/Heat (1995)/heat.mkv") != "WHOLE ON" {
		t.Fatal("copied twice")
	}
	if _, err := os.Lstat(dst + "/Films/gone.mkv"); text(t, dst+"/Films/alien.mkv") != "film two" || !os.IsNotExist(err) {
		t.Fatal("not as the old folder is")
	}
	// Cut off between the rename and the note about it.
	m = libraryMove(t, h, OpLibraryMove, LibraryMove{})
	m.Phase = PhaseCopying
	must(t, h.saveLibraryMove(*m))
	must(t, h.MoveLibrary(ctx, m.ID))
	if m = libraryMove(t, h, OpLibraryMove, LibraryMove{}); m.Phase != PhaseCopied || m.To != "new/Films" {
		t.Fatalf("%+v", m)
	}
	_ = old
}

// The copying of a library is a task of the one who asked; erasing the old
// files is not another one, and a refusal of the media server is told.
func TestLibraryMoveIsATask(t *testing.T) {
	h, _, _, _, _ := libraryHelper(t)
	h.Tasks = &tasks.Store{Dir: t.TempDir(), Live: t.TempDir()}
	job := func(id string) {
		must(t, h.RunJob(ctx, "move-library", id, func(ctx context.Context) error { return h.MoveLibrary(ctx, id) }))
	}
	m := libraryMove(t, h, OpLibraryMoveStart, films)
	job(m.ID)
	m.Error = "refused"
	libraryMove(t, h, OpLibraryMoveStop, *m)
	libraryMove(t, h, OpLibraryMoveStop, LibraryMove{ID: m.ID}) // the result was seen
	m = libraryMove(t, h, OpLibraryMoveStart, films)
	job(m.ID)
	libraryMove(t, h, OpLibraryMoveSwitched, *m)
	job(m.ID)
	l, err := h.Tasks.List()
	must(t, err)
	if len(l) != 3 || l[0].State != tasks.OK || l[1].State != tasks.Failed || l[1].Error != "refused" || l[2].State != tasks.OK {
		t.Fatalf("%+v", l)
	}
	for _, x := range l {
		if x.Kind != "library_move" || x.Object != "Films" || x.User != "anna" {
			t.Errorf("%+v", x)
		}
	}
}
