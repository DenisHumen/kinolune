// SPDX-License-Identifier: MPL-2.0

package files

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

func place(t *testing.T, kind string) *FS {
	t.Helper()
	dir := t.TempDir()
	f, err := Open(Place{ID: kind, Kind: kind, Write: true, Trash: true, Versions: true, path: dir, file: 0o660, dir: 0o770 | fs.ModeSetgid}, "anna")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(f.Close)
	return f
}

func put(t *testing.T, f *FS, name, text string) {
	t.Helper()
	p := filepath.Join(f.path, name)
	if err := os.MkdirAll(filepath.Dir(p), 0o770); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(text), 0o660); err != nil {
		t.Fatal(err)
	}
}

func text(t *testing.T, f *FS, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(f.path, name))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func names(list []Entry) string {
	var out []string
	for _, e := range list {
		n := e.Name
		if e.Dir {
			n += "/"
		}
		out = append(out, n)
	}
	return strings.Join(out, " ")
}

func quiet(Progress) {}

func TestPlacesFollowTheSettings(t *testing.T) {
	s := samba.Settings{Folders: []samba.Folder{
		{ID: "all", Name: "All", Pool: "tank", Dir: "all", Everyone: samba.Write, Trash: true},
		{ID: "read", Name: "Read", Pool: "tank", Dir: "read", Everyone: samba.Read, People: map[string]string{"anna": samba.None, "ben": samba.Write}},
		{ID: "hers", Name: "Hers", Pool: "tank", Dir: "hers", Everyone: samba.None, People: map[string]string{"anna": samba.Write}},
		{ID: "moves", Name: "Moves", Pool: "tank", Dir: "moves", Everyone: samba.Write, MoveTo: "two"},
		{ID: "last", Name: "Last", Pool: "tank", Dir: "last", Everyone: samba.Write, MoveTo: "two", MoveClosed: true},
	}}
	see := func(user string) string {
		var out []string
		for _, p := range Places(s, user) {
			a := p.ID
			if p.Write {
				a += "+"
			}
			out = append(out, a)
		}
		return strings.Join(out, " ")
	}
	if got := see("anna"); got != "home+ media+ all+ hers+ moves+ last" {
		t.Error(got)
	}
	if got := see("ben"); got != "home+ media+ all+ read+ moves+ last" {
		t.Error(got)
	}
	if got := see("eve"); got != "home+ media+ all+ read moves+ last" {
		t.Error(got)
	}
}

// Nothing outside the folder is read, written, moved or erased.
func TestNoWayOut(t *testing.T) {
	f := place(t, KindFolder)
	out := t.TempDir()
	if err := os.WriteFile(filepath.Join(out, "secret"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	put(t, f, "a/b", "b")
	for name, to := range map[string]string{"abs": out, "up": "../" + filepath.Base(out), "file": filepath.Join(out, "secret")} {
		if err := os.Symlink(to, filepath.Join(f.path, name)); err != nil {
			t.Fatal(err)
		}
	}
	bad := []string{"..", "../x", "a/../../x", "/../x", "a/..", "./a", "a//b", "a\x00b", "abs/secret", "up/secret", "file", ".trash", ".trash/ben/x", "a/.snapshots", ".kinolune-upload-1"}
	for _, p := range bad {
		if r, _, err := f.File(p); err == nil {
			r.Close()
			t.Errorf("read %q", p)
		}
		if _, _, err := f.Put(Upload{Path: p + "/new", Size: 1}, 0, strings.NewReader("x")); err == nil {
			t.Errorf("written below %q", p)
		}
		if err := f.Mkdir(p, "new"); err == nil && p != "" {
			t.Errorf("folder below %q", p)
		}
		if _, err := f.Move(context.Background(), "a/b", f, p, "", false, Ask, quiet); err == nil {
			t.Errorf("moved to %q", p)
		}
	}
	list, _, err := f.List("")
	if err != nil || names(list) != "a/" {
		t.Errorf("links that lead out are shown: %s %v", names(list), err)
	}
	// A link itself may be thrown away; what it points at stays.
	if err := f.Delete("abs"); err != nil {
		t.Fatal(err)
	}
	if err := f.Erase("abs"); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadDir(out); len(got) != 1 {
		t.Fatalf("outside: %v", got)
	}
}

func TestLinkOutIsNotFound(t *testing.T) {
	dir := t.TempDir()
	if err := os.Symlink("/etc", filepath.Join(dir, "out")); err != nil {
		t.Fatal(err)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if _, err := root.Open("out/passwd"); Code(err) != "not_found" {
		t.Errorf("%q: %v", Code(err), err)
	}
}

func TestNames(t *testing.T) {
	for _, n := range []string{"", ".", "..", "a/b", "a\\b", "CON:", "a\nb", ".trash", ".kinolune-x", "x ", " x", "x.", "a?", "\xff", strings.Repeat("a", 256)} {
		if ValidName(n) == nil {
			t.Errorf("%q", n)
		}
	}
	for _, n := range []string{"Фільм (2007).mkv", ".env", "a b", "日本", "it's"} {
		if err := ValidName(n); err != nil {
			t.Errorf("%q: %v", n, err)
		}
	}
}

func TestReadOnly(t *testing.T) {
	f := place(t, KindFolder)
	put(t, f, "a", "a")
	w := place(t, KindHome)
	f.Write = false
	ctx := context.Background()
	for what, err := range map[string]error{
		"mkdir":  f.Mkdir("", "x"),
		"delete": f.Delete("a"),
		"erase":  f.Erase(""),
		"upload": func() error { _, _, err := f.Put(Upload{Path: "x", Size: 1}, 0, strings.NewReader("x")); return err }(),
		"have":   func() error { _, _, err := f.Have(Upload{Path: "x", Size: 1}); return err }(),
		"move":   func() error { _, err := f.Move(ctx, "a", w, "", "", false, Ask, quiet); return err }(),
		"into":   func() error { _, err := w.Move(ctx, "a", f, "", "", true, Ask, quiet); return err }(),
		"back":   func() error { _, err := f.Restore("a"); return err }(),
	} {
		if !errors.Is(err, ErrReadOnly) {
			t.Errorf("%s: %v", what, err)
		}
	}
	if _, err := f.Move(ctx, "a", w, "", "", true, Ask, quiet); err != nil {
		t.Errorf("a copy out of it: %v", err)
	}
}

func TestUploadGoesOn(t *testing.T) {
	f := place(t, KindFolder)
	when := time.Date(2026, 5, 4, 3, 2, 1, 0, time.UTC)
	u := Upload{Path: "Films/New/film.mkv", Size: 10, Time: when}
	if have, done, err := f.Have(u); have != 0 || done || err != nil {
		t.Fatal(have, done, err)
	}
	// The network goes after four bytes.
	have, name, err := f.Put(u, 0, io.MultiReader(strings.NewReader("0123"), broken{}))
	if have != 4 || name != "" || err == nil {
		t.Fatal(have, name, err)
	}
	list, _, _ := f.List("Films/New")
	if len(list) != 0 {
		t.Fatalf("a part is shown: %v", list)
	}
	if have, _, err = f.Have(u); have != 4 || err != nil {
		t.Fatal(have, err)
	}
	// From the wrong place: told where to go on.
	if have, _, err = f.Put(u, 6, strings.NewReader("6789")); have != 4 || !errors.Is(err, ErrOffset) {
		t.Fatal(have, err)
	}
	// More bytes than the file has are not taken.
	if have, name, err = f.Put(u, 4, strings.NewReader("456789 and more")); have != 10 || name != u.Path || err != nil {
		t.Fatal(have, name, err)
	}
	if got := text(t, f, u.Path); got != "0123456789" {
		t.Fatal(got)
	}
	fi, _ := os.Stat(filepath.Join(f.path, u.Path))
	if !fi.ModTime().Equal(when) || fi.Mode().Perm() != 0o660 {
		t.Errorf("%v %v", fi.ModTime(), fi.Mode())
	}
	// The same file again: done. Another one with this name: asked.
	if have, done, err := f.Have(u); have != 10 || !done || err != nil {
		t.Error(have, done, err)
	}
	other := Upload{Path: u.Path, Size: 3, Time: when}
	if _, _, err := f.Have(other); !errors.Is(err, ErrExists) {
		t.Error(err)
	}
	if _, _, err := f.Put(other, 0, strings.NewReader("new")); !errors.Is(err, ErrExists) {
		t.Error(err)
	}
	other.Taken = Keep
	if _, name, err := f.Put(other, 3, strings.NewReader("")); name != "Films/New/film (2).mkv" || err != nil {
		t.Error(name, err)
	}
	other.Taken = Replace
	if _, name, err := f.Put(other, 0, strings.NewReader("new")); name != u.Path || err != nil || text(t, f, u.Path) != "new" {
		t.Error(name, err)
	}
	if in, _, err := f.InTrash("Films/New"); names(in) != "film.mkv" || err != nil {
		t.Errorf("the replaced one: %v %v", in, err)
	}
	if _, _, err := f.Have(Upload{Path: "big", Size: 1 << 44}); !errors.Is(err, ErrNoRoom) {
		t.Error(err)
	}
	if _, name, err := f.Put(Upload{Path: "empty"}, 0, strings.NewReader("")); name != "empty" || err != nil {
		t.Error(name, err)
	}
	// Given up: nothing is left.
	gone := Upload{Path: "gone", Size: 9}
	_, _, _ = f.Put(gone, 0, strings.NewReader("123"))
	if err := f.Forget(gone); err != nil {
		t.Error(err)
	}
	for _, e := range f.names(".trash/anna") {
		if strings.HasPrefix(e.Name(), uploadPrefix) {
			t.Errorf("left: %s", e.Name())
		}
	}
}

type broken struct{}

func (broken) Read([]byte) (int, error) { return 0, errors.New("the network went") }

func TestTrash(t *testing.T) {
	f := place(t, KindFolder)
	put(t, f, "Docs/a.txt", "one")
	put(t, f, "Docs/sub/b.txt", "b")
	old := time.Now().AddDate(-1, 0, 0)
	for _, p := range []string{"Docs/a.txt", "Docs/sub/b.txt"} {
		if err := os.Chtimes(filepath.Join(f.path, p), old, old); err != nil {
			t.Fatal(err)
		}
	}
	check := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	if in, _, err := f.InTrash(""); len(in) != 0 || err != nil {
		t.Fatal(in, err)
	}
	check(f.Delete("Docs/a.txt"))
	put(t, f, "Docs/a.txt", "two")
	check(f.Delete("Docs/a.txt"))
	in, _, err := f.InTrash("Docs")
	check(err)
	if names(in) != "a (2).txt a.txt" {
		t.Fatal(names(in))
	}
	// The month counts from now, and the time of the file is its own.
	fi, err := os.Stat(filepath.Join(f.path, ".trash/anna/Docs/a.txt"))
	check(err)
	if !fi.ModTime().Equal(old.Truncate(time.Nanosecond)) || time.Since(accessed(fi)) > time.Minute {
		t.Errorf("%v %v", fi.ModTime(), accessed(fi))
	}
	to, err := f.Restore("Docs/a.txt")
	check(err)
	if to != "Docs/a.txt" || text(t, f, to) != "one" {
		t.Fatal(to)
	}
	if to, err = f.Restore("Docs/a (2).txt"); err != nil || to != "Docs/a (2).txt" {
		t.Fatal(to, err)
	}
	if _, err := os.Stat(filepath.Join(f.path, ".trash/anna/Docs")); err == nil {
		t.Error("an empty folder is left in the trash")
	}
	// A whole folder, and back to a place that is taken by now.
	check(f.Delete("Docs"))
	if fi, err := os.Stat(filepath.Join(f.path, ".trash/anna/Docs/sub/b.txt")); err != nil || time.Since(accessed(fi)) > time.Minute {
		t.Errorf("a file deep in it would be erased at once: %v", err)
	}
	put(t, f, "Docs/a.txt", "three")
	if to, err = f.Restore("Docs"); err != nil || to != "Docs (2)" || text(t, f, "Docs (2)/sub/b.txt") != "b" {
		t.Fatal(to, err)
	}
	check(f.Delete("Docs"))
	check(f.Delete("Docs (2)"))
	check(f.Erase("Docs"))
	if in, _, _ := f.InTrash(""); names(in) != "Docs (2)/" {
		t.Error(names(in))
	}
	check(f.Erase(""))
	if in, _, _ := f.InTrash(""); len(in) != 0 {
		t.Error(names(in))
	}
	if f.Delete("") == nil || f.Delete("no-such") == nil {
		t.Error("deleted what is not there")
	}
	// A folder without a trash erases at once.
	f.Place.Trash = false
	put(t, f, "x", "x")
	check(f.Delete("x"))
	if in, _, _ := f.InTrash(""); len(in) != 0 {
		t.Error(names(in))
	}
}

// BUG-867: the person who deletes does not own the files, so their times are
// not theirs to set. Needs two people: as root, or
//
//	go test -c ./internal/files && unshare --map-auto --map-root-user ./files.test -test.run TrashOfFilesOfOthers
func TestTrashOfFilesOfOthers(t *testing.T) {
	if os.Getuid() != 0 {
		t.Skip("needs root")
	}
	if dir := os.Getenv("KINOLUNE_TEST_OTHERS"); dir != "" { // the person
		f, err := Open(Place{ID: "x", Kind: KindFolder, Write: true, Trash: true, path: dir, file: 0o660, dir: 0o770}, "anna")
		if err != nil {
			t.Fatal(err)
		}
		if err := Become(1001, 1001, nil); err != nil {
			t.Fatal(err)
		}
		if err := errors.Join(f.Delete("one.mkv"), f.Delete("Films")); err != nil {
			t.Fatal(err)
		}
		return
	}
	f := place(t, KindFolder)
	files := []string{"one.mkv", "Films/two.mkv", "Films/sub/three.mkv"}
	for _, p := range files {
		put(t, f, p, p)
	}
	old := time.Now().AddDate(-1, 0, 0).Truncate(time.Second)
	if err := filepath.WalkDir(f.path, func(p string, e fs.DirEntry, err error) error {
		mode := fs.FileMode(0o644) // as an app leaves them: the group only reads
		if e.IsDir() {
			mode = 0o770
		}
		return errors.Join(err, os.Chown(p, 1000, 1001), os.Chmod(p, mode), os.Chtimes(p, old, old))
	}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(50 * time.Millisecond)
	before := time.Now().Add(-20 * time.Millisecond)
	cmd := exec.Command(os.Args[0], "-test.run=^TestTrashOfFilesOfOthers$")
	cmd.Env = append(os.Environ(), "KINOLUNE_TEST_OTHERS="+f.path)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	for _, p := range files {
		fi, err := os.Stat(filepath.Join(f.path, ".trash/anna", p))
		if err != nil {
			t.Fatal(err)
		}
		if time.Unix(fi.Sys().(*syscall.Stat_t).Ctim.Unix()).Before(before) {
			t.Errorf("%s: nothing says when it was deleted", p)
		}
		if !fi.ModTime().Equal(old) {
			t.Errorf("%s: lost its own date: %v", p, fi.ModTime())
		}
	}
	if n := len(f.names(".trash/anna/Films")); n != 2 {
		t.Errorf("%d names in the folder", n)
	}
}

func TestMove(t *testing.T) {
	a, b := place(t, KindFolder), place(t, KindHome)
	b.Place.file, b.Place.dir = 0o600, 0o700
	ctx := context.Background()
	put(t, a, "one/x.txt", "x")
	put(t, a, "one/two/y.txt", "y")
	for _, dir := range []string{"one", "one/two"} {
		if _, err := a.Move(ctx, "one", a, dir, "", false, Ask, quiet); !errors.Is(err, ErrInside) {
			t.Errorf("into itself: %v", err)
		}
		if _, err := a.Move(ctx, "one", a, dir, "", true, Ask, quiet); !errors.Is(err, ErrInside) {
			t.Errorf("a copy into itself: %v", err)
		}
	}
	// A new name.
	if to, err := a.Move(ctx, "one/x.txt", a, "one", "z.txt", false, Ask, quiet); to != "one/z.txt" || err != nil {
		t.Fatal(to, err)
	}
	// A copy beside it, and with the progress.
	var last Progress
	if to, err := a.Move(ctx, "one", a, "", "", true, Ask, func(p Progress) { last = p }); to != "one (2)" || err != nil || last.Done != 2 || last.Total != 2 {
		t.Fatal(to, err, last)
	}
	put(t, b, "one/x", "theirs")
	if _, err := a.Move(ctx, "one", b, "", "", false, Ask, quiet); !errors.Is(err, ErrExists) {
		t.Fatal(err)
	}
	if to, err := a.Move(ctx, "one", b, "", "", false, Keep, quiet); to != "one (2)" || err != nil || text(t, b, "one (2)/two/y.txt") != "y" {
		t.Fatal(to, err)
	}
	fi, _ := os.Stat(filepath.Join(b.path, "one (2)/two/y.txt"))
	if fi.Mode().Perm() != 0o600 {
		t.Errorf("the family still reads it: %v", fi.Mode())
	}
	if _, err := os.Stat(filepath.Join(a.path, "one")); err == nil {
		t.Error("it is still there")
	}
	if to, err := a.Move(ctx, "one (2)", b, "", "one", true, Replace, quiet); to != "one" || err != nil || text(t, b, "one/z.txt") != "x" {
		t.Fatal(to, err)
	}
	if in, _, _ := b.InTrash("one"); names(in) != "x" {
		t.Errorf("the replaced folder: %v", in)
	}
	// Stopped: nothing half-made stays.
	stop, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := a.Move(stop, "one (2)", b, "", "three", true, Ask, quiet); !errors.Is(err, context.Canceled) {
		t.Error(err)
	}
	if list := b.names(".trash/anna"); slices.ContainsFunc(list, func(e fs.DirEntry) bool { return strings.HasPrefix(e.Name(), copyPrefix) }) {
		t.Errorf("%v", list)
	}
}

// "Photos/Photos" goes up and replaces the folder it lies in: the folder would
// go to the trash, or for good, with the source inside (BUG-922).
func TestMoveDoesNotReplaceWhatItLiesIn(t *testing.T) {
	for _, trash := range []bool{true, false} {
		for _, cp := range []bool{true, false} {
			f := place(t, KindFolder)
			f.Place.Trash = trash
			put(t, f, "Photos/Photos/a.jpg", "a")
			put(t, f, "Photos/b.jpg", "b")
			if _, err := f.Move(t.Context(), "Photos/Photos", f, "", "", cp, Replace, quiet); !errors.Is(err, ErrHolds) {
				t.Errorf("trash %v, copy %v: %v", trash, cp, err)
			}
			if _, err := os.Stat(filepath.Join(f.path, "Photos/Photos/a.jpg")); err != nil {
				t.Errorf("trash %v, copy %v: lost: %v", trash, cp, err)
			}
		}
	}
}

// To another disk a move is a copy, and it may take hours: what came or
// changed in the old folder meanwhile, and what is not copied, stays (BUG-923).
func TestMoveToAnotherDiskErasesOnlyWhatItCopied(t *testing.T) {
	a, b := place(t, KindFolder), place(t, KindHome)
	old := renameAt
	t.Cleanup(func() { renameAt = old })
	renameAt = func(from *FS, p string, to *FS, q string) error {
		if from.ID != to.ID {
			return unix.EXDEV
		}
		return old(from, p, to, q)
	}
	put(t, a, "d/1/one.mkv", "one")
	put(t, a, "d/2/two.mkv", "two")
	put(t, a, "d/3/three.mkv", "three")
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(os.Symlink("one.mkv", filepath.Join(a.path, "d/1/link.mkv")))
	once := false
	_, err := a.Move(t.Context(), "d", b, "", "", false, Ask, func(p Progress) {
		if p.Done == 0 || once {
			return
		}
		once = true
		put(t, a, "d/late.mkv", "late")
		for _, n := range []string{"1/one", "2/two", "3/three"} {
			if n[2:] == strings.TrimSuffix(p.Name, ".mkv") {
				put(t, a, "d/"+n+".mkv", "a longer version")
			}
		}
	})
	if !errors.Is(err, ErrLeft) {
		t.Error("says that all of it moved:", err)
	}
	if text(t, a, "d/late.mkv") != "late" {
		t.Error("late")
	}
	if to, err := os.Readlink(filepath.Join(a.path, "d/1/link.mkv")); err != nil || to != "one.mkv" {
		t.Error(to, err)
	}
	same := 0
	for _, n := range []string{"1/one", "2/two", "3/three"} {
		if fi, err := os.Stat(filepath.Join(a.path, "d/"+n+".mkv")); err == nil {
			same++
			if fi.Size() != int64(len("a longer version")) {
				t.Errorf("%s: copied and not erased", n)
			}
		}
		if _, err := os.Stat(filepath.Join(b.path, "d/"+n+".mkv")); err != nil {
			t.Error(err)
		}
	}
	if same != 1 {
		t.Errorf("%d files left of the three", same)
	}
	// Nothing in the way: nothing stays.
	put(t, a, "e/x/y.txt", "y")
	if to, err := a.Move(t.Context(), "e", b, "", "", false, Ask, quiet); to != "e" || err != nil {
		t.Error(to, err)
	}
	if _, err := os.Stat(filepath.Join(a.path, "e")); err == nil {
		t.Error("the old folder is there")
	}
}

func TestZip(t *testing.T) {
	f := place(t, KindFolder)
	put(t, f, "d/a/x.txt", "x")
	put(t, f, "d/y.txt", "y")
	put(t, f, "d/.trash/anna/old", "old")
	_ = os.Symlink("/etc/passwd", filepath.Join(f.path, "d/a/passwd"))
	var b bytes.Buffer
	if err := f.Zip(context.Background(), "d", []string{"a", "y.txt"}, &b); err != nil {
		t.Fatal(err)
	}
	z, err := zip.NewReader(bytes.NewReader(b.Bytes()), int64(b.Len()))
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, e := range z.File {
		got = append(got, e.Name)
	}
	if strings.Join(got, " ") != "a/ a/x.txt y.txt" {
		t.Error(got)
	}
	for _, n := range []string{"..", "a/x.txt", ".trash", ""} {
		if f.Zip(context.Background(), "d", []string{n}, io.Discard) == nil {
			t.Errorf("%q", n)
		}
	}
}

func TestVersions(t *testing.T) {
	f := place(t, KindMedia)
	old := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	for i, s := range []struct{ id, text string }{{"20260102T000000Z", "one"}, {"20260103T000000Z", "one"}, {"20260104T000000Z", "other"}, {"20260105T000000Z", "now!!"}} {
		p := "tank/.snapshots/" + s.id + "/Docs/a.txt"
		put(t, f, p, s.text)
		when := old.AddDate(0, 0, max(1, i))
		_ = os.Chtimes(filepath.Join(f.path, p), when, when)
	}
	put(t, f, "tank/Docs/a.txt", "now!!")
	_ = os.Chtimes(filepath.Join(f.path, "tank/Docs/a.txt"), old, old.AddDate(0, 0, 3))
	list, err := f.VersionsOf("tank/Docs/a.txt")
	if err != nil || len(list) != 2 || list[0].Size != 5 || list[1].ID != "20260103T000000Z" {
		t.Fatalf("%+v %v", list, err)
	}
	r, _, err := f.Version("tank/Docs/a.txt", list[1].ID)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	if b, _ := io.ReadAll(r); string(b) != "one" {
		t.Errorf("%s", b)
	}
	if _, _, err := f.Version("tank/Docs/a.txt", ".."); err == nil {
		t.Error("a version by a path")
	}
	if list, err := f.VersionsOf("on-the-system-disk"); len(list) != 0 || err != nil {
		t.Error(list, err)
	}
}

// Blocks shared on btrfs take no room: moving more than is free has to work.
// A real copy of the same file is refused before the first byte.
func TestCopyAsksForRoomOnlyWhenItNeedsIt(t *testing.T) {
	from, to := place(t, KindHome), place(t, KindFolder)
	put(t, from, "films/big", "")
	if err := os.Truncate(filepath.Join(from.path, "films/big"), 1<<43); err != nil {
		t.Skip(err)
	}
	old := clone
	t.Cleanup(func() { clone = old })
	clone = func(w, r *os.File) error { return syscall.EXDEV }
	if _, err := from.copyAll(t.Context(), "films", to, "a", func(Progress) {}); !errors.Is(err, ErrNoRoom) {
		t.Errorf("a real copy: %v", err)
	}
	clone = func(w, r *os.File) error { return nil }
	if _, err := from.copyAll(t.Context(), "films", to, "b", func(Progress) {}); err != nil {
		t.Errorf("shared blocks: %v", err)
	}
}

func TestPrepare(t *testing.T) {
	f := place(t, KindFolder)
	put(t, f, "a", "a")
	if err := f.Prepare("a", os.Getgid()); err != nil && os.Getuid() == 0 {
		t.Fatal(err)
	}
	if fi, err := os.Stat(filepath.Join(f.path, ".trash")); err != nil || !fi.IsDir() {
		t.Fatal(err)
	}
	_ = os.Remove(filepath.Join(f.path, ".trash"))
	put(t, f, ".trash", "a file of somebody")
	if f.Prepare("a", os.Getgid()) == nil || f.Delete("a") == nil {
		t.Error("the trash is a file")
	}
	if text(t, f, "a") != "a" {
		t.Error("lost")
	}
}

func accessed(fi fs.FileInfo) time.Time {
	return time.Unix(fi.Sys().(*syscall.Stat_t).Atim.Unix())
}

// twoDisks: a and b are on different ones, and every copy is a real one.
func twoDisks(t *testing.T) (a, b *FS) {
	t.Helper()
	oldRename, oldClone := renameAt, clone
	t.Cleanup(func() { renameAt, clone = oldRename, oldClone })
	renameAt = func(from *FS, p string, to *FS, q string) error {
		if from.ID != to.ID {
			return unix.EXDEV
		}
		return oldRename(from, p, to, q)
	}
	clone = func(w, r *os.File) error { return unix.EXDEV }
	return place(t, KindFolder), place(t, KindHome)
}

// Two names of one file: erasing the first changes the ctime of the second,
// which nobody touched (BUG-923).
func TestMoveToAnotherDiskTakesHardLinks(t *testing.T) {
	a, b := twoDisks(t)
	put(t, a, "d/one", "film")
	if err := os.Link(filepath.Join(a.path, "d/one"), filepath.Join(a.path, "d/two")); err != nil {
		t.Skip(err)
	}
	if _, err := a.Move(t.Context(), "d", b, "", "", false, Ask, quiet); err != nil {
		t.Error(err)
	}
	if _, err := os.Lstat(filepath.Join(a.path, "d")); err == nil {
		t.Error("a part of it stayed")
	}
	if text(t, b, "d/one")+text(t, b, "d/two") != "filmfilm" {
		t.Error("content")
	}
}

// "Replace" from another disk: no room for the new one, and the old one was
// gone already; for good, where a folder has no trash (BUG-927).
func TestReplaceKeepsTheOldOneUntilTheNewOneIsThere(t *testing.T) {
	a, b := twoDisks(t)
	b.Place.Trash = false
	put(t, a, "big", "")
	if err := os.Truncate(filepath.Join(a.path, "big"), 1<<43); err != nil {
		t.Skip(err)
	}
	for _, cp := range []bool{true, false} {
		put(t, b, "big", "the old one")
		if _, err := a.Move(t.Context(), "big", b, "", "", cp, Replace, quiet); !errors.Is(err, ErrNoRoom) {
			t.Fatal(err)
		}
		if text(t, b, "big") != "the old one" {
			t.Error("lost")
		}
	}
	// With room it is replaced, on one disk too.
	put(t, a, "x", "new")
	put(t, b, "x", "old")
	if p, err := a.Move(t.Context(), "x", b, "", "", false, Replace, quiet); p != "x" || err != nil || text(t, b, "x") != "new" {
		t.Error(p, err)
	}
	put(t, b, "d/x", "newer")
	if p, err := b.Move(t.Context(), "d/x", b, "", "", false, Replace, quiet); p != "x" || err != nil || text(t, b, "x") != "newer" {
		t.Error(p, err)
	}
}

// Nothing of the old place is erased before the new one is on its disk (BUG-926).
func TestMoveToAnotherDiskOutlivesAPowerCut(t *testing.T) {
	a, b := twoDisks(t)
	old := flush
	t.Cleanup(func() { flush = old })
	broken := errors.New("the disk is broken")
	flush = func(f *FS, dir string) error {
		if text(t, b, "d/x") != "x" || text(t, a, "d/x") != "x" {
			t.Error("too late or too early")
		}
		return broken
	}
	put(t, a, "d/x", "x")
	if _, err := a.Move(t.Context(), "d", b, "", "", false, Ask, quiet); !errors.Is(err, broken) {
		t.Error(err)
	}
	if text(t, a, "d/x") != "x" {
		t.Error("erased")
	}
}
