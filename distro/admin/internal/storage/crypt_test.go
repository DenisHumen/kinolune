// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

// cryptRun gives every disk a LUKS UUID and counts what is called; fail stops a
// command that begins with it.
type cryptRun struct {
	fakeRun
	fail string
}

func (r *cryptRun) Run(ctx context.Context, in, name string, args ...string) (string, error) {
	cmd := name + " " + strings.Join(args, " ")
	if r.fail != "" && strings.HasPrefix(cmd, r.fail) {
		r.calls = append(r.calls, cmd)
		return "no", errors.New("exit status 1")
	}
	if name == "cryptsetup" && args[0] == "luksUUID" {
		r.calls = append(r.calls, cmd)
		c := args[1][len(args[1])-1:]
		return strings.Repeat(c, 8) + "-1111-2222-3333-444444444444\n", nil
	}
	return r.fakeRun.Run(ctx, in, name, args...)
}

func cryptPaths(t *testing.T) Paths {
	p := paths(t)
	p.Keys, p.Mapper, p.Crypttab = filepath.Join(t.TempDir(), "keys"), filepath.Join(t.TempDir(), "mapper"), filepath.Join(t.TempDir(), "crypttab")
	for _, d := range []string{p.Keys, p.Mapper} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	for f, s := range map[string]string{filepath.Join(p.Keys, "kinolune-root.key"): "x", p.Crypttab: "# a comment\nkinolune-root UUID=aa none luks\n"} {
		if err := os.WriteFile(f, []byte(s), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return p
}

func read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestKeys(t *testing.T) {
	k := newKey()
	if !regexp.MustCompile(`^([cbdefghijklnrtuv]{8}-){7}[cbdefghijklnrtuv]{8}$`).MatchString(k) || k == newKey() {
		t.Fatal("not a key like that of the system disk")
	}
	for _, typed := range []string{k, strings.ToUpper(k), strings.ReplaceAll(k, "-", " "), " " + strings.ReplaceAll(k, "-", "") + "\n"} {
		if got, ok := ParseKey(typed); !ok || got != k {
			t.Errorf("%q is not read as the key", typed)
		}
	}
	for _, bad := range []string{"", k[:70], k + "c", "a" + k[1:]} {
		if _, ok := ParseKey(bad); ok {
			t.Errorf("%q is read as a key", bad)
		}
	}
}

func TestCreateEncrypted(t *testing.T) {
	p := cryptPaths(t)
	r := &cryptRun{}
	c := &Creator{Run: r, Paths: p, Encrypt: true}
	if _, err := c.Create(context.Background(), "films", GoalMirror, []Disk{{Path: "/dev/vdb", Size: gib(8)}, {Path: "/dev/vdc", Size: gib(8)}}); err != nil {
		t.Fatal(err)
	}
	x := info(p, "films")
	if x.Crypt == "" || !x.Encrypted || c.Key == "" {
		t.Fatalf("%+v", x)
	}
	if got := read(t, p.keyFile(x.Crypt)); got != c.Key {
		t.Error("the system keeps another key than the person has got")
	}
	if fi, _ := os.Stat(p.keyFile(x.Crypt)); fi.Mode().Perm() != 0o600 {
		t.Errorf("others can read the key: %v", fi.Mode())
	}
	calls := strings.Join(r.calls, "\n")
	if strings.Contains(calls, c.Key) {
		t.Error("the key stands in a command line, where every program sees it")
	}
	a, b := filepath.Join(p.Mapper, "kpool_"+x.Crypt+"_bbbbbbbb"), filepath.Join(p.Mapper, "kpool_"+x.Crypt+"_cccccccc")
	if !regexp.MustCompile(`mkfs\.btrfs [^\n]* ` + a + " " + b).MatchString(calls) {
		t.Errorf("btrfs does not lie on the volumes:\n%s", calls)
	}
	if regexp.MustCompile(`mkfs[^\n]* /dev/vd`).MatchString(calls) {
		t.Error("btrfs lies on the disks themselves")
	}
	tab := read(t, p.Crypttab)
	if !strings.HasPrefix(tab, "# a comment\nkinolune-root UUID=aa none luks\n") || strings.Count(tab, "kpool_"+x.Crypt+"_") != 2 || strings.Count(tab, "nofail") != 2 {
		t.Errorf("crypttab:\n%s", tab)
	}
}

func TestEncryptNeedsEncryptedSystem(t *testing.T) {
	p := cryptPaths(t)
	_ = os.Remove(filepath.Join(p.Keys, "kinolune-root.key"))
	r := &cryptRun{}
	_, err := (&Creator{Run: r, Paths: p, Encrypt: true}).Create(context.Background(), "films", GoalMirror, []Disk{{Path: "/dev/vdb", Size: gib(8)}, {Path: "/dev/vdc", Size: gib(8)}})
	if re := (*RefusedError)(nil); !errors.As(err, &re) || re.Code != RefuseKeyExposed {
		t.Fatal(err)
	}
	if slices.ContainsFunc(r.calls, func(c string) bool { return strings.HasPrefix(c, "wipefs") || strings.HasPrefix(c, "cryptsetup") }) {
		t.Errorf("disks were touched: %q", r.calls)
	}
}

// What did not become a pool leaves no keys, no volumes and no lines behind.
func TestCreateEncryptedFails(t *testing.T) {
	for _, step := range []string{"cryptsetup luksFormat", "cryptsetup open", "mkfs.btrfs"} {
		p := cryptPaths(t)
		r := &cryptRun{fail: step}
		if _, err := (&Creator{Run: r, Paths: p, Encrypt: true}).Create(context.Background(), "films", GoalMirror, []Disk{{Path: "/dev/vdb", Size: gib(8)}, {Path: "/dev/vdc", Size: gib(8)}}); err == nil {
			t.Fatal(step, "went well")
		}
		if tab := read(t, p.Crypttab); strings.Contains(tab, "kpool_") {
			t.Errorf("%s: crypttab:\n%s", step, tab)
		}
		if left, _ := filepath.Glob(filepath.Join(p.Keys, "kinolune-pool-*")); len(left) > 0 {
			t.Errorf("%s: keys are left: %q", step, left)
		}
	}
}

func TestFindLockedPool(t *testing.T) {
	p := cryptPaths(t)
	disk := func(dev string) string {
		return `{"path":"` + dev + `","type":"disk","size":8589934592,"fstype":"crypto_LUKS","uuid":"u` + dev + `","label":"kinolune:films:0123456789ab","model":"WD Red","serial":"S` + dev + `"}`
	}
	r := &cryptRun{fakeRun: fakeRun{out: map[string]string{"lsblk": `{"blockdevices":[` + disk("/dev/vdb") + "," + disk("/dev/vdc") + `]}`}}}
	found, err := FindPools(context.Background(), r, p)
	if err != nil || len(found) != 1 {
		t.Fatalf("%+v %v", found, err)
	}
	f := found[0]
	if f.Name != "films" || !f.Locked || !f.Encrypted || !f.NeedsKey || len(f.Disks) != 2 || f.Disks[0].Device != "/dev/vdb" || f.Problem != "" {
		t.Errorf("%+v", f)
	}
	refused := func(c *Creator, code string) {
		t.Helper()
		_, _, err := c.BringIn(context.Background(), f.UUID, "films")
		if re := (*RefusedError)(nil); !errors.As(err, &re) || re.Code != code {
			t.Errorf("want %s: %v", code, err)
		}
		if left, _ := filepath.Glob(filepath.Join(p.Keys, "kinolune-pool-*")); len(left) > 0 {
			t.Errorf("%s: a key is left: %q", code, left)
		}
	}
	refused(&Creator{Run: r, Paths: p}, RefuseKeyNeeded)
	refused(&Creator{Run: r, Paths: p, Key: "what?"}, RefuseKeyWrong)
	r.fail = "cryptsetup open --test-passphrase"
	refused(&Creator{Run: r, Paths: p, Key: newKey()}, RefuseKeyWrong)
	_ = os.Remove(filepath.Join(p.Keys, "kinolune-root.key"))
	refused(&Creator{Run: r, Paths: p, Key: newKey()}, RefuseKeyExposed)
}

func TestBacking(t *testing.T) {
	was := sysBlock
	sysBlock = t.TempDir()
	defer func() { sysBlock = was }()
	slaves, disk := filepath.Join(sysBlock, "dm-3", "slaves"), filepath.Join(sysBlock, "sdb")
	for _, d := range []string{slaves, disk} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(disk, filepath.Join(slaves, "sdb")); err != nil {
		t.Fatal(err)
	}
	if got := Backing("/dev/dm-3"); got != "/dev/sdb" {
		t.Error(got)
	}
	if got := Backing("/dev/sdc"); got != "/dev/sdc" {
		t.Error(got)
	}
	_ = os.Remove(disk) // pulled out
	if got := Backing("/dev/dm-3"); got != "" {
		t.Error(got)
	}
}

// A replaced disk that is plugged in again is let go at once; one that is just
// joining, and is not in the pool yet, never.
func TestStrangers(t *testing.T) {
	p := cryptPaths(t)
	dev := t.TempDir()
	var vs []volume
	var used []string
	for i, name := range []string{"kpool_a_1", "kpool_a_2", "kpool_a_old", "kpool_a_new", "kpool_a_lost"} {
		vs = append(vs, volume{Name: name})
		if name == "kpool_a_lost" {
			continue // not open
		}
		at := filepath.Join(dev, "dm-"+string(rune('0'+i)))
		if err := os.WriteFile(at, nil, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(at, filepath.Join(p.Mapper, name)); err != nil {
			t.Fatal(err)
		}
		if i < 2 {
			used = append(used, at)
		}
	}
	names := func(ds []Disk) string {
		var out []string
		for _, d := range ds {
			out = append(out, strings.TrimPrefix(filepath.Base(d.Path), "kpool_a_"))
		}
		return strings.Join(out, " ")
	}
	full := map[string]bool{"kpool_a_1": true, "kpool_a_2": true, "kpool_a_old": true}
	if gone, open := strangers(p, vs, used, full, true); names(gone) != "old" || names(open) != "old" {
		t.Errorf("while a disk may be joining: %q, open %q", names(gone), names(open))
	}
	if gone, open := strangers(p, vs, used, nil, false); names(gone) != "old new lost" || names(open) != "old new" {
		t.Errorf("later: %q, open %q", names(gone), names(open))
	}
}
