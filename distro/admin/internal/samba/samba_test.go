// SPDX-License-Identifier: MPL-2.0

package samba

import (
	"flag"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"syscall"
	"testing"
)

var update = flag.Bool("update", false, "rewrite the image's default kinolune.conf")

// imageConf is the rendered default that ships in the image.
const imageConf = "../../../rootfs/etc/samba/smb.conf.d/kinolune.conf"

func TestImageDefaultIsRendered(t *testing.T) {
	want := Render(Settings{})
	if *update {
		if err := os.WriteFile(imageConf, []byte(want), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	got, err := os.ReadFile(imageConf)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != want {
		t.Fatalf("%s is not Render(defaults); run go test ./internal/samba -update", imageConf)
	}
}

func lines(s string) map[string]bool {
	m := map[string]bool{}
	for _, l := range strings.Split(s, "\n") {
		m[strings.TrimSpace(l)] = true
	}
	return m
}

func TestDefaultsNoGuest(t *testing.T) {
	conf := Render(Settings{})
	l := lines(conf)
	for _, want := range []string{
		"map to guest = Never", "restrict anonymous = 2", "[Media]", "[Users]", "[TimeMachine]",
		"guest ok = no", "valid users = @alpha-users @wheel @alpha-admin", "hide unreadable = yes",
		"fruit:time machine = yes", "path = /var/srv/timemachine/%U", "force group = alpha-users",
	} {
		if !l[want] {
			t.Errorf("missing %q", want)
		}
	}
	for _, bad := range []string{"guest ok = yes", "map to guest = Bad User", "read list = nobody"} {
		if l[bad] {
			t.Errorf("unexpected %q", bad)
		}
	}
	shares := Shares(Settings{})
	if len(shares) != 3 || shares[0].Guest {
		t.Errorf("%+v", shares)
	}
}

func TestGuestReadOnlyMedia(t *testing.T) {
	conf := Render(Settings{MediaGuestRead: true, TimeMachineOff: true})
	media, rest, _ := strings.Cut(strings.SplitN(conf, "[Media]", 2)[1], "[Users]")
	ml := lines(media)
	for _, want := range []string{"guest ok = yes", "read list = nobody", "valid users = @alpha-users @wheel @alpha-admin nobody"} {
		if !ml[want] {
			t.Errorf("Media: missing %q", want)
		}
	}
	// The guest never reaches the personal folders.
	if strings.Contains(rest, "guest ok = yes") || strings.Contains(rest, "nobody") {
		t.Errorf("guest outside Media:\n%s", rest)
	}
	if strings.Contains(conf, "[TimeMachine]") {
		t.Error("TimeMachine share rendered while off")
	}
	gl := lines(strings.SplitN(conf, "[Media]", 2)[0])
	if !gl["map to guest = Bad User"] || !gl["restrict anonymous = 0"] {
		t.Errorf("global guest policy:\n%s", conf)
	}
}

func TestTimeMachineLimit(t *testing.T) {
	const line = "fruit:time machine max size = 300G"
	if l := section(Render(Settings{MacsLimit: 300}), "TimeMachine"); !l[line] {
		t.Errorf("no %q in %v", line, l)
	}
	if strings.Contains(Render(Settings{}), "max size") {
		t.Error("a limit of nothing")
	}
}

func TestSettingsRoundTrip(t *testing.T) {
	p := filepath.Join(t.TempDir(), "x", "settings.json")
	if s, err := LoadSettings(p); err != nil || !reflect.DeepEqual(s, Settings{}) {
		t.Fatalf("missing file: %+v %v", s, err)
	}
	want := Settings{MediaGuestRead: true, TimeMachineOff: true, Folders: []Folder{{ID: "0123456789ab", Name: "Фото", Pool: "tank", Dir: "Фото", Everyone: Read, People: map[string]string{"anna": Write}}}}
	if err := SaveSettings(p, want); err != nil {
		t.Fatal(err)
	}
	if got, err := LoadSettings(p); err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("%+v %v", got, err)
	}
	if err := os.WriteFile(p, []byte("{"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadSettings(p); err == nil {
		t.Fatal("broken file accepted")
	}
}

// Share comments are English fallbacks (Windows clients show them as is; the
// admin UI localizes by share name), and the rendered config uses the same.
func TestShareCommentsAreEnglish(t *testing.T) {
	conf := lines(Render(Settings{}))
	for _, sh := range Shares(Settings{}) {
		for _, r := range sh.Comment {
			if r > 0x7e {
				t.Fatalf("share %s: comment %q is not English", sh.Name, sh.Comment)
			}
		}
		if !conf["comment = "+sh.Comment] {
			t.Fatalf("share %s: comment %q not in the rendered config", sh.Name, sh.Comment)
		}
	}
}

func section(conf, name string) map[string]bool {
	_, rest, _ := strings.Cut(conf, "\n["+name+"]\n")
	body, _, _ := strings.Cut(rest, "\n[")
	return lines(body)
}

func TestFolderAccess(t *testing.T) {
	people := map[string]string{"anna": Write, "bob": Read, "eve": None}
	for _, tc := range []struct {
		name string
		f    Folder
		want []string
		not  []string
	}{
		{"everyone writes, but", Folder{Everyone: Write, People: people},
			[]string{"read only = no", "read list = bob", "invalid users = eve", "valid users = @alpha-users @wheel @alpha-admin"}, []string{"write list = anna"}},
		{"everyone reads, but", Folder{Everyone: Read, People: people},
			[]string{"read only = yes", "write list = anna", "invalid users = eve"}, []string{"read list = bob"}},
		{"only some", Folder{Everyone: None, People: people},
			[]string{"read only = yes", "write list = anna", "valid users = anna bob"}, []string{"invalid users = eve"}},
		{"nobody", Folder{Everyone: None}, []string{"read only = yes", "valid users = nobody"}, nil},
		{"on the way", Folder{Everyone: Write, People: people, MoveTo: "new"},
			[]string{"read only = no"}, nil},
		{"the last look of a move", Folder{Everyone: Write, People: people, MoveTo: "new", MoveClosed: true},
			[]string{"read only = yes"}, []string{"read only = no", "write list = anna"}},
	} {
		tc.f.Name, tc.f.Pool, tc.f.Dir = "Дім 1", "tank", "Дім 1"
		l := section(Render(Settings{Folders: []Folder{tc.f}}), "Дім 1")
		for _, w := range append(tc.want, "path = /var/srv/pools/tank/shares/Дім 1", "guest ok = no") {
			if !l[w] {
				t.Errorf("%s: no %q in %v", tc.name, w, l)
			}
		}
		for _, w := range tc.not {
			if l[w] {
				t.Errorf("%s: unexpected %q", tc.name, w)
			}
		}
	}
}

func TestFolderTrashAndVersions(t *testing.T) {
	f := Folder{Name: "Docs", Pool: "tank", Dir: "Docs", Everyone: Read, Trash: true, Versions: true}
	l := section(Render(Settings{Folders: []Folder{f}}), "Docs")
	for _, w := range []string{"vfs objects = shadow_copy2 recycle catia fruit streams_xattr", "recycle:repository = .trash/%U",
		"shadow:snapdir = /var/srv/pools/tank/snapshots/shares", "shadow:mountpoint = /var/srv/pools/tank/shares"} {
		if !l[w] {
			t.Errorf("no %q in %v", w, l)
		}
	}
	f.Trash, f.Versions = false, false
	if l := section(Render(Settings{Folders: []Folder{f}}), "Docs"); !l["vfs objects = catia fruit streams_xattr"] {
		t.Errorf("%v", l)
	}
}

func TestFolderNames(t *testing.T) {
	for _, ok := range []string{"Docs", "Сімейні фото 2026", "a-b_c"} {
		if err := ValidFolderName(ok); err != nil {
			t.Errorf("%q: %v", ok, err)
		}
	}
	for _, bad := range []string{"", " a", "a ", "a  b", ".hidden", "a/b", "..", "a]b", "a%U", "a\nroot preexec = x", "a;b", "a#b", "a=b", "a$",
		"Media", "GLOBAL", "homes", "TimeMachine", strings.Repeat("я", 41), "a\"b", "a\\b", "\xff"} {
		if ValidFolderName(bad) == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

// The top of Media answers with the storage that has the most room, the rest
// for itself (BUG-879). A link to another file system stands for a storage.
func TestFreeSpaceOfMedia(t *testing.T) {
	script, err := filepath.Abs("../../../rootfs" + FreeCommand)
	if err != nil {
		t.Fatal(err)
	}
	total := func(p string) uint64 {
		var st syscall.Statfs_t
		if err := syscall.Statfs(p, &st); err != nil {
			t.Skip(err)
		}
		return st.Blocks * uint64(st.Bsize) / 1024 //nolint:unconvert,gosec // differs between systems
	}
	free := func(p string) uint64 {
		var st syscall.Statfs_t
		_ = syscall.Statfs(p, &st)
		return st.Bavail * uint64(st.Bsize) / 1024 //nolint:unconvert,gosec // differs between systems
	}
	top, other := t.TempDir(), "/dev/shm"
	if total(top) == total(other) {
		t.Skip("one file system")
	}
	if free(top) > free(other) {
		// The storage has to be the larger one.
		var err error
		if top, err = os.MkdirTemp(other, "media"); err != nil {
			t.Skip(err)
		}
		defer os.RemoveAll(top)
		other = t.TempDir()
	}
	if err := os.Mkdir(filepath.Join(top, "empty"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(other, filepath.Join(top, "tank")); err != nil {
		t.Fatal(err)
	}
	for at, want := range map[string]uint64{".": total(other), "tank": total(other), "empty": total(top)} {
		cmd := exec.Command(script, at)
		cmd.Dir, cmd.Env = top, append(os.Environ(), "MEDIA_TOP="+top)
		out, err := cmd.Output()
		if got, _, _ := strings.Cut(string(out), " "); err != nil || got != strconv.FormatUint(want, 10) {
			t.Errorf("%s: %q, want the size %d (%v)", at, out, want, err)
		}
	}
}
