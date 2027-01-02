// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// folderHelper: pools "tank" and "new", both mounted.
func folderHelper(t *testing.T) (*Helper, *fakeRunner, map[string]uint64) {
	t.Helper()
	h, r, dir := newHelper(t)
	h.Storage = storage.Paths{Units: dir + "/units", Pools: dir + "/pools", Media: dir + "/media", Work: dir + "/work"}
	free := map[string]uint64{"tank": 100 << 30, "new": 100 << 30}
	must(t, os.MkdirAll(h.Storage.Units, 0o755))
	for name := range free {
		where := filepath.Join(h.Storage.Pools, name)
		must(t, os.MkdirAll(filepath.Join(where, samba.FoldersDir), 0o755))
		unit := strings.ReplaceAll(strings.Trim(where, "/"), "/", "-") + ".mount"
		must(t, os.WriteFile(filepath.Join(h.Storage.Units, unit), []byte("[Mount]\nWhere="+where+"\n"), 0o644))
	}
	h.Usage = func(d string) (uint64, uint64, bool) {
		n, ok := free[filepath.Base(d)]
		return 200 << 30, n, ok
	}
	h.Chown = func(string, int, int) error { return nil }
	return h, r, free
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func makeFolder(t *testing.T, h *Helper, f samba.Folder) samba.Folder {
	t.Helper()
	resp, err := h.Handle(ctx, Request{Op: OpFolderCreate, Folder: &f})
	must(t, err)
	return resp.Settings.Folders[len(resp.Settings.Folders)-1]
}

func text(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	must(t, err)
	return string(b)
}

func TestFolderCreate(t *testing.T) {
	h, r, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{ID: "x", Dir: "../../etc", MoveTo: "new", Name: "Docs", Pool: "tank", Everyone: samba.Read,
		People: map[string]string{"anna": samba.Write}, Trash: true})
	if f.Dir != "Docs" || f.MoveTo != "" || !samba.ValidFolderID(f.ID) {
		t.Fatalf("%+v", f)
	}
	for _, d := range []string{"Docs", "Docs/.trash"} {
		fi, err := os.Stat(filepath.Join(h.Storage.Pools, "tank/shares", d))
		must(t, err)
		if fi.Mode().Perm() != 0o770 || fi.Mode()&os.ModeSetgid == 0 {
			t.Errorf("%s: %v", d, fi.Mode())
		}
	}
	if !strings.Contains(text(t, h.Paths.SambaConf), "\n[Docs]\n") {
		t.Fatal("not rendered")
	}
	for _, bad := range []struct {
		f    samba.Folder
		code string
	}{
		{samba.Folder{Name: "docs", Pool: "tank", Everyone: samba.Read}, CodeConflict},
		{samba.Folder{Name: "a]\nx", Pool: "tank", Everyone: samba.Read}, CodeBadRequest},
		{samba.Folder{Name: "B", Pool: "tank", Everyone: "all"}, CodeBadRequest},
		{samba.Folder{Name: "B", Pool: "tank", Everyone: samba.Read, People: map[string]string{"carla": samba.Read}}, CodeBadRequest},
		{samba.Folder{Name: "B", Pool: "tank", Everyone: samba.Read, People: map[string]string{"@wheel": samba.Read}}, CodeBadRequest},
		{samba.Folder{Name: "B", Pool: "../tank", Everyone: samba.Read}, CodeNotFound},
	} {
		if _, err := h.Handle(ctx, Request{Op: OpFolderCreate, Folder: &bad.f}); code(err) != bad.code {
			t.Errorf("%+v: %v", bad.f, err)
		}
	}
	// Samba refuses: nothing is left.
	r.fail["testparm"] = true
	if _, err := h.Handle(ctx, Request{Op: OpFolderCreate, Folder: &samba.Folder{Name: "B", Pool: "tank", Everyone: samba.Read}}); err == nil {
		t.Fatal("accepted")
	}
	if _, err := os.Stat(filepath.Join(h.Storage.Pools, "tank/shares/B")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the folder stayed")
	}
	if s, _ := samba.LoadSettings(h.Paths.Settings); len(s.Folders) != 1 {
		t.Fatalf("%+v", s)
	}
}

func TestFolderSettingsStayApart(t *testing.T) {
	h, _, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Read, People: map[string]string{"boris": samba.Write}})
	// The switches cannot bring folders of their own nor lose the real ones.
	resp, err := h.Handle(ctx, Request{Op: OpSharingSet, Settings: &samba.Settings{MediaGuestRead: true, Folders: []samba.Folder{{Name: "Root", Dir: "../../.."}}}})
	must(t, err)
	if fs := resp.Settings.Folders; len(fs) != 1 || fs[0].Name != "Docs" || !resp.Settings.MediaGuestRead {
		t.Fatalf("%+v", resp.Settings)
	}
	// Neither the pool nor the place of the files changes with the rest.
	resp, err = h.Handle(ctx, Request{Op: OpFolderSet, Folder: &samba.Folder{ID: f.ID, Name: "Papers", Pool: "new", Dir: "x", Everyone: samba.None, People: map[string]string{"boris": samba.Read}}})
	must(t, err)
	if g := resp.Settings.Folders[0]; g.Name != "Papers" || g.Pool != "tank" || g.Dir != "Docs" || g.People["boris"] != samba.Read {
		t.Fatalf("%+v", g)
	}
	// A deleted user leaves the folders.
	_, err = h.Handle(ctx, Request{Op: OpUserDelete, User: "boris", Actor: "anna", ActorPassword: goodPW})
	must(t, err)
	if s, _ := samba.LoadSettings(h.Paths.Settings); len(s.Folders[0].People) != 0 {
		t.Fatalf("%+v", s)
	}
	if !strings.Contains(text(t, h.Paths.SambaConf), "valid users = nobody") {
		t.Fatal("the last one gone must not open the folder to all")
	}
}

func TestFolderDelete(t *testing.T) {
	h, r, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write})
	shares := filepath.Join(h.Storage.Pools, "tank/shares")
	must(t, os.WriteFile(shares+"/Docs/a", []byte("a"), 0o600))
	_, err := h.Handle(ctx, Request{Op: OpFolderDelete, Folder: &samba.Folder{ID: f.ID}})
	must(t, err)
	if text(t, shares+"/Docs/a") != "a" || strings.Contains(text(t, h.Paths.SambaConf), "[Docs]") {
		t.Fatal("files gone or share still there")
	}
	// The files that stayed are taken only when asked to.
	again := samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write}
	if _, err := h.Handle(ctx, Request{Op: OpFolderCreate, Folder: &again}); code(err) != CodeConflict || !strings.Contains(err.Error(), "files_there") {
		t.Fatal(err)
	}
	resp, err := h.Handle(ctx, Request{Op: OpFolderCreate, Folder: &again, Adopt: true})
	must(t, err)
	del := Request{Op: OpFolderDelete, Folder: &samba.Folder{ID: resp.Settings.Folders[0].ID}, Erase: true, Actor: "anna", ActorPassword: "guess"}
	if _, err := h.Handle(ctx, del); code(err) != CodeDenied {
		t.Fatal(err)
	}
	del.ActorPassword = goodPW
	_, err = h.Handle(ctx, del)
	must(t, err)
	if !slices.ContainsFunc(r.argvs(), func(a string) bool {
		return strings.HasPrefix(a, "systemd-run") && strings.HasSuffix(a, " tidy-folders")
	}) {
		t.Fatal(r.argvs())
	}
	h.TidyFolders(ctx)
	if left, _ := os.ReadDir(shares); len(left) != 0 {
		t.Fatal(left)
	}
}

func startMove(t *testing.T, h *Helper, f samba.Folder) {
	t.Helper()
	resp, err := h.Handle(ctx, Request{Op: OpFolderMove, Folder: &samba.Folder{ID: f.ID, Pool: "new"}})
	must(t, err)
	if resp.Settings.Folders[0].MoveTo != "new" || !strings.Contains(text(t, h.Paths.SambaConf), "read only = no") {
		t.Fatalf("%+v", resp.Settings)
	}
}

func TestFolderMove(t *testing.T) {
	h, _, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write, Trash: true})
	old, dst := filepath.Join(h.Storage.Pools, "tank/shares"), filepath.Join(h.Storage.Pools, "new/shares")
	must(t, os.MkdirAll(old+"/Docs/in/side", 0o750))
	must(t, os.WriteFile(old+"/Docs/in/side/a", []byte("hello"), 0o640))
	// Deleted yesterday, written years ago: a month in the trash still.
	must(t, os.MkdirAll(old+"/Docs/.trash/anna", 0o700))
	must(t, os.WriteFile(old+"/Docs/.trash/anna/t", nil, 0o600))
	must(t, os.Chtimes(old+"/Docs/.trash/anna/t", h.now().AddDate(0, 0, -1), time.Unix(0, 0)))
	// Files of an earlier folder with the same name, and of a move cut off.
	must(t, os.MkdirAll(dst+"/Docs", 0o700))
	must(t, os.MkdirAll(dst+"/"+movingPrefix+f.ID+"/half", 0o700))
	startMove(t, h, f)
	if _, err := h.Handle(ctx, Request{Op: OpFolderDelete, Folder: &samba.Folder{ID: f.ID}}); code(err) != CodeConflict {
		t.Fatal("changed on the way:", err)
	}
	must(t, h.MoveFolder(ctx, f.ID))
	s, err := samba.LoadSettings(h.Paths.Settings)
	must(t, err)
	if g := s.Folders[0]; g.Pool != "new" || g.Dir != "Docs-2" || g.MoveTo != "" || g.MoveError != "" {
		t.Fatalf("%+v", g)
	}
	if text(t, dst+"/Docs-2/in/side/a") != "hello" {
		t.Fatal("content")
	}
	h.TidyFolders(ctx)
	if _, err := os.Stat(dst + "/Docs-2/.trash/anna/t"); err != nil {
		t.Fatal("the move emptied the trash:", err)
	}
	if fi, _ := os.Stat(dst + "/Docs-2/in/side/a"); fi.Mode().Perm() != 0o640 {
		t.Fatal(fi.Mode())
	}
	if left, _ := os.ReadDir(old); len(left) != 0 {
		t.Fatal("the old files stayed", left)
	}
	if left, _ := os.ReadDir(dst); len(left) != 2 {
		t.Fatal(left)
	}
	if !strings.Contains(text(t, h.Paths.SambaConf), "read only = no") {
		t.Fatal("still closed for writing")
	}
	must(t, h.MoveFolder(ctx, f.ID)) // done already
}

func TestFolderMoveNoRoom(t *testing.T) {
	h, _, free := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write})
	at := filepath.Join(h.Storage.Pools, "tank/shares/Docs/a")
	must(t, os.WriteFile(at, []byte("hello"), 0o640))
	startMove(t, h, f)
	free["new"] = 1 << 20
	if err := h.MoveFolder(ctx, f.ID); !errors.Is(err, errNoRoom) {
		t.Fatal(err)
	}
	s, _ := samba.LoadSettings(h.Paths.Settings)
	if g := s.Folders[0]; g.Pool != "tank" || g.MoveTo != "" || g.MoveError != "no_room" || text(t, at) != "hello" {
		t.Fatalf("%+v", g)
	}
}

// People work in the folder while it is copied, and a cut does not begin anew.
func TestFolderMoveWhilePeopleWork(t *testing.T) {
	h, _, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write})
	old, tmp := filepath.Join(h.Storage.Pools, "tank/shares/Docs"), filepath.Join(h.Storage.Pools, "new/shares", movingPrefix+f.ID)
	long := time.Now().Add(-time.Hour)
	for _, n := range []string{"same", "edited", "gone", "chmod"} {
		must(t, os.WriteFile(old+"/"+n, []byte(n), 0o640))
		must(t, os.Chtimes(old+"/"+n, long, long))
	}
	time.Sleep(1100 * time.Millisecond) // what was there before the move began
	startMove(t, h, f)
	// The machine goes down after the first round.
	cut, stop := context.WithCancel(ctx)
	usage := h.Usage
	run := h.Run
	h.Run = runnerFunc(func(c context.Context, in, name string, args ...string) (string, error) {
		if name == "btrfs" && slices.Contains(args, "sync") {
			stop()
		}
		return run.Run(c, in, name, args...)
	})
	if err := h.MoveFolder(cut, f.ID); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	h.Run, h.Usage = run, usage
	was, err := os.Stat(tmp + "/same")
	must(t, err)
	// Work goes on meanwhile.
	must(t, os.WriteFile(old+"/edited", []byte("edited twice"), 0o640))
	must(t, os.Remove(old+"/gone"))
	must(t, os.Chmod(old+"/chmod", 0o600))
	must(t, os.WriteFile(old+"/added", []byte("added"), 0o640))
	must(t, h.MoveFolder(ctx, f.ID))
	s, err := samba.LoadSettings(h.Paths.Settings)
	must(t, err)
	if g := s.Folders[0]; g.Pool != "new" || g.Busy() || g.MoveClosed || g.MoveDir != "" {
		t.Fatalf("%+v", g)
	}
	at := filepath.Join(h.Storage.Pools, "new/shares/Docs")
	if text(t, at+"/edited") != "edited twice" || text(t, at+"/added") != "added" {
		t.Error("the work of the meantime is lost")
	}
	if _, err := os.Stat(at + "/gone"); err == nil {
		t.Error("a deleted file came back")
	}
	if fi, _ := os.Stat(at + "/chmod"); fi.Mode().Perm() != 0o600 {
		t.Error("new rights are lost:", fi.Mode())
	}
	if now, _ := os.Stat(at + "/same"); !os.SameFile(was, now) {
		t.Error("copied twice")
	}
}

type runnerFunc func(ctx context.Context, in, name string, args ...string) (string, error)

func (f runnerFunc) Run(ctx context.Context, in, name string, args ...string) (string, error) {
	return f(ctx, in, name, args...)
}

// A person stops the move from the history of tasks: the folder stays where
// it is, whole and open for writing, and nothing is left on the other pool.
func TestFolderMoveStopped(t *testing.T) {
	h, _, _ := folderHelper(t)
	h.Tasks = &tasks.Store{Dir: t.TempDir(), Live: t.TempDir(), Every: 2 * time.Millisecond}
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write})
	at := filepath.Join(h.Storage.Pools, "tank/shares/Docs/a")
	must(t, os.WriteFile(at, []byte("hello"), 0o640))
	startMove(t, h, f)
	must(t, h.Tasks.Ask("move-folder/"+f.ID, "anna"))
	usage := h.Usage
	h.Usage = func(dir string) (uint64, uint64, bool) {
		if l, _ := h.Tasks.List(); strings.HasSuffix(dir, "new") && l[0].State == tasks.Running {
			_, _ = h.Tasks.Stop(l[0].ID)
			time.Sleep(50 * time.Millisecond)
		}
		return usage(dir)
	}
	err := h.RunJob(ctx, "move-folder", f.ID, func(ctx context.Context) error { return h.MoveFolder(ctx, f.ID) })
	if err == nil {
		t.Fatal("it was moved")
	}
	s, _ := samba.LoadSettings(h.Paths.Settings)
	if g := s.Folders[0]; g.Pool != "tank" || g.MoveTo != "" || g.MoveError != "" || text(t, at) != "hello" {
		t.Errorf("%+v", g)
	}
	if left, _ := os.ReadDir(filepath.Join(h.Storage.Pools, "new/shares")); len(left) != 0 {
		t.Errorf("left on the other pool: %v", left)
	}
	if !strings.Contains(text(t, h.Paths.SambaConf), "read only = no") {
		t.Error("still closed for writing")
	}
	if l, _ := h.Tasks.List(); len(l) != 1 || l[0].State != tasks.Stopped || l[0].Kind != "folder_move" || l[0].Object != "Docs" || l[0].User != "anna" {
		t.Errorf("%+v", l)
	}
}

func TestFolderMoveGoesOn(t *testing.T) {
	h, r, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write})
	startMove(t, h, f)
	half := filepath.Join(h.Storage.Pools, "new/shares", movingPrefix+f.ID)
	must(t, os.MkdirAll(half, 0o700))
	runs := func() (n int) {
		for _, a := range r.argvs() {
			if strings.HasSuffix(a, "move-folder "+f.ID) {
				n++
			}
		}
		return n
	}
	r.reset()
	r.out["systemctl show"] = "active\n"
	h.TidyFolders(ctx)
	if _, err := os.Stat(half); err != nil || runs() != 0 {
		t.Fatal("a running move was touched")
	}
	r.out["systemctl show"] = "inactive\n"
	h.TidyFolders(ctx)
	if runs() != 1 {
		t.Fatal(r.argvs())
	}
	must(t, h.RenderBoot(ctx))
	if runs() != 2 {
		t.Fatal(r.argvs())
	}
}

// inAMonth: what the test puts into the trash was moved there 31 days ago.
func inAMonth() func() time.Time {
	now := time.Now().AddDate(0, 0, 31)
	return func() time.Time { return now }
}

func TestTrashIsEmptied(t *testing.T) {
	h, _, _ := folderHelper(t)
	makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write, Trash: true})
	docs := filepath.Join(h.Storage.Pools, "tank/shares/Docs")
	h.Now = inAMonth()
	for path, age := range map[string]int{"old-live": 90, ".trash/anna/in/old": 31, ".trash/anna/new": 29} {
		at := filepath.Join(docs, path)
		must(t, os.MkdirAll(filepath.Dir(at), 0o700))
		must(t, os.WriteFile(at, nil, 0o600))
		must(t, os.Chtimes(at, h.now().AddDate(0, 0, -age), time.Unix(0, 0)))
	}
	h.TidyFolders(ctx)
	for path, stays := range map[string]bool{"old-live": true, ".trash/anna/in": false, ".trash/anna/new": true} {
		if _, err := os.Stat(filepath.Join(docs, path)); (err == nil) != stays {
			t.Errorf("%s: %v", path, err)
		}
	}
}

// boris is deleted and added again: he gets another number, so what is called
// by his name in the trash must be free for him.
func TestTheTrashOfADeletedPersonIsPutAway(t *testing.T) {
	h, _, _ := folderHelper(t)
	h.Paths.Media = t.TempDir()
	makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Write, Trash: true})
	var trash []string
	for _, dir := range []string{h.Paths.Media, filepath.Join(h.Paths.Media, "tank"), filepath.Join(h.sharesDir("tank"), "Docs")} {
		at := filepath.Join(dir, samba.Trash)
		must(t, os.MkdirAll(filepath.Join(at, "boris"), 0o700))
		must(t, os.MkdirAll(filepath.Join(at, "anna"), 0o700))
		trash = append(trash, at)
	}
	_, err := h.Handle(ctx, Request{Op: OpUserDelete, Actor: "anna", ActorPassword: goodPW, User: "boris"})
	must(t, err)
	for _, at := range trash {
		left, _ := os.ReadDir(at)
		if len(left) != 2 || left[0].Name() != "anna" || !strings.HasPrefix(left[1].Name(), "deleted-boris-") {
			t.Errorf("%s: %v", at, left)
		}
	}
}

// BUG-867: who deletes the file of somebody else cannot write the time of
// access. The move into the trash itself says when it was deleted.
func TestTrashKeepsWhatWasJustMovedThere(t *testing.T) {
	h, _, _ := folderHelper(t)
	h.Paths.Media = t.TempDir()
	at := filepath.Join(h.Paths.Media, ".trash/anna/film")
	must(t, os.MkdirAll(filepath.Dir(at), 0o700))
	for day, stays := range map[int]bool{0: true, 29: true, 31: false} {
		must(t, os.WriteFile(at, nil, 0o600))
		must(t, os.Chtimes(at, time.Unix(0, 0), time.Unix(0, 0)))
		h.Now = func() time.Time { return time.Now().AddDate(0, 0, day) }
		h.TidyFolders(ctx)
		if _, err := os.Stat(at); (err == nil) != stays {
			t.Errorf("day %d: %v", day, err)
		}
	}
}

// Of films and of people's own folders too, and never through a link that
// somebody put in place of the trash.
func TestTrashOfFilmsAndPeople(t *testing.T) {
	h, _, _ := folderHelper(t)
	h.Paths.Media, h.Paths.Users = t.TempDir(), t.TempDir()
	h.Now = inAMonth()
	old := func(at string, age int) string {
		t.Helper()
		must(t, os.MkdirAll(filepath.Dir(at), 0o700))
		must(t, os.WriteFile(at, nil, 0o600))
		when := h.now().AddDate(0, 0, -age)
		must(t, os.Chtimes(at, when, when))
		return at
	}
	gone := []string{
		old(filepath.Join(h.Paths.Media, ".trash/anna/film"), 31),
		old(filepath.Join(h.Paths.Media, "tank/.trash/anna/film"), 31),
		old(filepath.Join(h.Paths.Users, "anna/.trash/anna/letter"), 31),
		old(filepath.Join(h.Paths.Media, ".trash/anna/.kinolune-upload-0123"), 8),
	}
	stay := []string{
		old(filepath.Join(h.Paths.Media, "film"), 90),
		old(filepath.Join(h.Paths.Media, ".trash/anna/.kinolune-upload-4567"), 6),
		old(filepath.Join(h.Paths.Users, "boris/dear/letter"), 90),
	}
	must(t, os.MkdirAll(filepath.Join(h.Paths.Users, "eve"), 0o700))
	must(t, os.Symlink("../boris", filepath.Join(h.Paths.Users, "eve/.trash")))
	h.TidyFolders(ctx)
	for _, p := range gone {
		if _, err := os.Stat(p); err == nil {
			t.Error("stays:", p)
		}
	}
	for _, p := range stay {
		if _, err := os.Stat(p); err != nil {
			t.Error(err)
		}
	}
}
