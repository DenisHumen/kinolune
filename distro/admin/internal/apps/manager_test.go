// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"
)

// system is a computer of folders: btrfs, systemd and Podman as far as an app
// sees them.
type system struct {
	t       *testing.T
	m       *Manager
	tags    map[string]string // image → digest in the registry
	bad     map[string]bool   // digests that do not start
	units   map[string]bool   // running
	calls   []string
	cut     int // the power goes at this command, 0: never
	away    map[string]bool
	job     string
	offline bool
	room    uint64
	enabled map[string]bool
	nested  bool   // the app has made a subvolume
	full    bool   // no snapshot can be written back
	failed  string // a unit
	pullErr error
}

var errPower = errors.New("the power is gone")

func digest(c string) string { return "sha256:" + strings.Repeat(c, 64) }

func newSystem(t *testing.T) *system {
	dir := t.TempDir()
	s := &system{t: t, tags: map[string]string{"nginx": digest("a")}, bad: map[string]bool{}, units: map[string]bool{}, away: map[string]bool{}, room: 1 << 40, enabled: map[string]bool{}}
	for _, p := range []string{"pools/tank/media/Films", "pools/big/media", "media/Old", "image/data/sub"} {
		if err := os.MkdirAll(filepath.Join(dir, p), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(dir, "image/data/first"), []byte("from the image"), 0o644); err != nil {
		t.Fatal(err)
	}
	s.m = &Manager{
		Run:      s,
		Render:   RenderConfig{Quadlets: filepath.Join(dir, "quadlets"), Units: filepath.Join(dir, "units"), State: filepath.Join(dir, "state"), Pools: filepath.Join(dir, "pools"), Folders: filepath.Join(dir, "run"), Helper: "helper", PeopleID: 990, LocalTime: true},
		Roots:    FolderRoots{Media: filepath.Join(dir, "media"), Pools: filepath.Join(dir, "pools")},
		Lock:     filepath.Join(dir, "lock"),
		Registry: s,
		Pools:    func() []string { return []string{"big", "tank"} },
		Usage: func(at string) (uint64, uint64, bool) {
			return 1 << 40, 1 << 39, !s.away[filepath.Base(at)]
		},
		Background: func(_ context.Context, _, _ string, args ...string) error { s.job = args[1]; return nil },
		Owner:      func(int, int) (int, int) { return os.Getuid(), os.Getgid() },
		Busy:       func() map[string]bool { return map[string]bool{"8080/tcp": true} },
		Machine:    "here",
		Settle:     time.Millisecond,
		ImageRoom:  func() uint64 { return s.room },
		Ranges:     []string{filepath.Join(dir, "subuid")},
	}
	return s
}

func (s *system) Digest(_ context.Context, image string) (string, error) {
	if s.offline {
		return "", errors.New("no network")
	}
	d := s.tags[image]
	if d == "" {
		return "", ErrNoImage
	}
	return d, nil
}

func (s *system) Run(ctx context.Context, _ string, name string, args ...string) (string, error) {
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	s.calls = append(s.calls, name+" "+strings.Join(args, " "))
	if s.cut > 0 && len(s.calls) >= s.cut {
		panic(errPower)
	}
	last := args[len(args)-1]
	switch name + " " + args[0] {
	case "btrfs subvolume":
		switch args[1] {
		case "create":
			return "", os.Mkdir(last, 0o755)
		case "delete":
			if s.nested && !slices.Contains(args, "--recursive") {
				return "", errors.New("Directory not empty")
			}
			return "", os.RemoveAll(last)
		case "list":
			if s.nested {
				return "ID 300 gen 9 top level 299 path apps/web/data/x\n", nil
			}
			return "", nil
		case "snapshot":
			if _, err := os.Lstat(last); err == nil {
				s.t.Errorf("a snapshot into %s, which is there", last)
			}
			if s.full && !slices.Contains(args, "-r") {
				return "", errors.New("no space left on device")
			}
			return "", os.CopyFS(last, os.DirFS(args[len(args)-2]))
		}
	case "systemctl enable":
		s.enabled[last] = true
	case "systemctl disable":
		delete(s.enabled, last)
	case "systemctl is-enabled":
		if !s.enabled[last] {
			return "disabled\n", errors.New("exit status 1")
		}
		return "enabled\n", nil
	case "systemctl start":
		for _, a := range s.m.All() {
			if a.Target() == last {
				for _, x := range a.Services {
					if b, err := os.ReadFile(filepath.Join(s.m.Render.Quadlets, a.ID, a.container(x.Name)+".container")); err != nil || !strings.Contains(string(b), x.Digest) {
						s.t.Errorf("started without its unit: %v", err)
					}
					s.units[a.ServiceUnit(x.Name)] = !s.bad[x.Digest]
					if s.bad[x.Digest] { // it spoils the data first
						_ = os.WriteFile(filepath.Join(s.m.Render.Dir(a.Pool, a.ID), "data", "first"), []byte("spoiled"), 0o644)
					}
				}
			}
		}
	case "systemctl stop":
		for _, u := range args[1:] {
			if !strings.HasPrefix(u, "--") && !strings.HasPrefix(u, "kinolune-appjob-") && !s.loaded(u) {
				return "", fmt.Errorf("Unit %s not loaded.", u)
			}
			delete(s.units, u)
		}
	case "systemctl show":
		if slices.Contains(args, "--value") {
			return "inactive\n", nil
		}
		var b strings.Builder
		for _, u := range args[2:] {
			state, falls := "inactive", 0
			if up, there := s.units[u]; up {
				state = "active"
			} else if u == s.failed {
				state = "failed"
			} else if there {
				state, falls = "activating", 9
			}
			load := "not-found"
			if s.loaded(u) {
				load = "loaded"
			}
			fmt.Fprintf(&b, "Id=%s\nLoadState=%s\nActiveState=%s\nNRestarts=%d\nMemoryCurrent=5\nCPUUsageNSec=[not set]\n\n", u, load, state, falls)
		}
		return b.String(), nil
	case "podman pull":
		return "", s.pullErr
	case "podman image":
		switch args[1] {
		case "exists":
			return "", errors.New("no")
		case "mount":
			return filepath.Join(filepath.Dir(s.m.Render.Pools), "image") + "\n", nil
		}
	case "journalctl --output=json":
		return `{"CONTAINER_NAME":"kinolune-app-web.main","MESSAGE":"\u001b[31mno\u001b[0m luck","__REALTIME_TIMESTAMP":"1000000"}` + "\n", nil
	}
	return "", nil
}

// loaded: systemd knows the unit, its file is there.
func (s *system) loaded(unit string) bool {
	if _, err := os.Stat(filepath.Join(s.m.Render.Units, unit)); err == nil {
		return true
	}
	found, _ := filepath.Glob(filepath.Join(s.m.Render.Quadlets, "*", strings.TrimSuffix(unit, ".service")+".container"))
	return len(found) > 0
}

// boot: systemd starts what is enabled, before any job goes on.
func (s *system) boot() {
	for _, a := range s.m.All() {
		if !s.enabled[a.Target()] {
			continue
		}
		b, _ := os.ReadFile(filepath.Join(s.m.Render.Quadlets, a.ID, a.container("main")+".container"))
		for d, bad := range s.bad {
			if bad && strings.Contains(string(b), d) {
				_ = os.WriteFile(filepath.Join(s.m.Render.Dir(a.Pool, a.ID), "data", "first"), []byte("spoiled"), 0o644)
			}
		}
	}
	s.job = ""
	s.m.Tidy(context.Background())
}

// work does the job, with the power going at command number cut (from now).
func (s *system) work(cut int) (err error) {
	defer func() {
		s.cut = 0
		if r := recover(); r != nil {
			if r != errPower { //nolint:errorlint // the very value
				panic(r)
			}
			err = errPower
			s.units = map[string]bool{}
		}
	}()
	if cut > 0 {
		s.cut = len(s.calls) + cut
	}
	return s.m.Job(context.Background(), s.job)
}

func (s *system) app() App {
	s.t.Helper()
	a, err := s.m.Load("web")
	if err != nil {
		s.t.Fatal(err)
	}
	return a
}

func (s *system) read(pool string) string {
	b, _ := os.ReadFile(filepath.Join(s.m.Render.Dir(pool, "web"), "data", "first"))
	return string(b)
}

func (s *system) installed() App {
	s.t.Helper()
	a := good()
	a.ID = ""
	a.Services[0].Mounts = []Mount{{Data: "data", Target: "/data", Write: true}}
	a.Services[0].Env = []Env{{Name: "P", Value: "x", Secret: true}}
	a.Services[0].Ports = []Port{{Host: 8081, Container: 80}}
	if _, err := s.m.Install(context.Background(), a); err != nil {
		s.t.Fatal(err)
	}
	if err := s.work(0); err != nil {
		s.t.Fatal(err)
	}
	return s.app()
}

// nothing of ours is left on the pools but the app itself (and its snapshot).
func (s *system) tidy(want ...string) {
	s.t.Helper()
	var got []string
	for _, p := range []string{"big", "tank"} {
		names, _ := os.ReadDir(filepath.Join(s.m.Render.Pools, p, "apps"))
		for _, n := range names {
			got = append(got, p+"/"+n.Name())
		}
	}
	if !slices.Equal(got, want) {
		s.t.Errorf("on the pools: %v, want %v", got, want)
	}
}

func TestInstall(t *testing.T) {
	s := newSystem(t)
	a := s.installed()
	if a.Phase != "" || a.Error != "" || a.Services[0].Digest != digest("a") || !a.Autostart {
		t.Errorf("%+v", a)
	}
	if s.read("tank") != "from the image" {
		t.Error("a new folder does not begin with what the image has")
	}
	if _, err := os.Stat(filepath.Join(s.m.Render.Dir("tank", "web"), recordName)); err != nil {
		t.Error(err)
	}
	v := s.m.List(context.Background())
	if len(v) != 1 || v[0].Status.State != "running" || v[0].Status.Memory != 5 || v[0].Services[0].Env[0].Value != "" {
		t.Errorf("%+v", v)
	}
	env := filepath.Join(s.m.Render.State, "web", "main.env")
	if fi, err := os.Stat(env); err != nil || fi.Mode().Perm() != 0o600 {
		t.Error(err, fi)
	}
	s.tidy("tank/web")
	if b, _ := os.ReadFile(s.m.Ranges[0]); string(b) != "containers:1879179264:268173312\n" {
		t.Errorf("%q", b)
	}
	// A new version of the system writes another unit: it is renewed at the start.
	unit := filepath.Join(s.m.Render.Quadlets, "web", "kinolune-app-web.main.container")
	was, _ := os.ReadFile(unit)
	_ = os.WriteFile(unit, []byte("old"), 0o644)
	s.m.Tidy(context.Background())
	if b, _ := os.ReadFile(unit); string(b) != string(was) {
		t.Error("the unit stays old")
	}
	// The same port again; then the one of a program of the system.
	for _, port := range []int{8081, 8080} {
		b := good()
		b.Services[0].Ports = []Port{{Host: port, Container: 80}}
		_, err := s.m.Install(context.Background(), b)
		var inv *Invalid
		if !errors.As(err, &inv) || inv.Problems[0].Code != "port_taken" {
			t.Errorf("port %d: %v", port, err)
		}
		// An app of the catalog takes the next one, and its page goes along.
		b.Catalog, b.Web = "x", &Web{Port: port}
		b.Title = fmt.Sprint("Web ", port)
		got, err := s.m.Install(context.Background(), b)
		if err != nil || got.Services[0].Ports[0].Host < 8082 || got.Web.Port != got.Services[0].Ports[0].Host {
			t.Errorf("%+v, %v", got, err)
		}
	}
}

func TestInstallTellsWhy(t *testing.T) {
	s := newSystem(t)
	for want, prepare := range map[string]func(a *App){
		ErrImage:      func(a *App) { a.Services[0].Image = "nothing" },
		ErrStart:      func(*App) { s.bad[digest("a")] = true },
		ErrPoolAway:   func(*App) {},
		ErrSystemFull: func(*App) { s.room = 1 << 30 },
	} {
		a := good()
		a.Title = want
		prepare(&a)
		got, err := s.m.Install(context.Background(), a)
		if err != nil {
			t.Fatal(err)
		}
		if want == ErrPoolAway {
			s.away["tank"] = true
		}
		if err := s.work(0); err == nil {
			t.Error("no error")
		}
		x, _ := s.m.Load(got.ID)
		if x.Phase != "" || x.Error != want || x.Detail == "" {
			t.Errorf("%s: %+v", want, x.State)
		}
		delete(s.away, "tank")
		delete(s.bad, digest("a"))
		s.room = 1 << 40
	}
}

func TestUpdateAndBack(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.installed()
	// Nothing newer.
	if _, err := s.m.Update(ctx, "web"); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err != nil || len(s.app().Before) > 0 {
		t.Error(err, s.app())
	}
	// Newer, and it works.
	s.tags["nginx"] = digest("b")
	s.m.LookForNewer(ctx)
	if !s.app().Newer {
		t.Error("the newer version was not seen")
	}
	_, _ = s.m.Update(ctx, "web")
	if err := s.work(0); err != nil {
		t.Fatal(err)
	}
	a := s.app()
	if a.Services[0].Digest != digest("b") || a.Before["main"] != digest("a") || a.Newer {
		t.Errorf("%+v", a)
	}
	s.tidy("tank/.before-web", "tank/web")
	// Newer, and it spoils everything: the version and the data come back.
	s.tags["nginx"], s.bad[digest("c")] = digest("c"), true
	_, _ = s.m.Update(ctx, "web")
	if err := s.work(0); err == nil {
		t.Error("no error")
	}
	a = s.app()
	if a.Services[0].Digest != digest("b") || a.Error != ErrUndone || !strings.Contains(a.Detail, "no luck") || s.read("tank") != "from the image" || !s.units[a.ServiceUnit("main")] {
		t.Errorf("%+v %q", a, s.read("tank"))
	}
	s.tidy("tank/web")
	// A good one again, and the person does not like it.
	s.tags["nginx"] = digest("d")
	_, _ = s.m.Update(ctx, "web")
	if err := s.work(0); err != nil {
		t.Fatal(err)
	}
	_ = os.WriteFile(filepath.Join(s.m.Render.Dir("tank", "web"), "data", "first"), []byte("new format"), 0o644)
	if _, err := s.m.Undo(ctx, "web"); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err != nil || s.app().Services[0].Digest != digest("b") || s.read("tank") != "from the image" {
		t.Error(err, s.app(), s.read("tank"))
	}
	if _, err := s.m.Undo(ctx, "web"); err == nil {
		t.Error("twice back")
	}
}

// The power goes at every command of every job. After the next start the app
// runs, with its data, on one pool.
func TestPowerCutAnywhere(t *testing.T) {
	ctx := context.Background()
	for _, job := range []string{"install", "update", "update bad", "undo", "move", "remove"} {
		for cut := 1; ; cut++ {
			s := newSystem(t)
			pool, want := "tank", []string{digest("a")}
			if job == "install" {
				a := good()
				a.Services[0].Mounts = []Mount{{Data: "data", Target: "/data", Write: true}}
				if _, err := s.m.Install(ctx, a); err != nil {
					t.Fatal(err)
				}
			} else {
				s.installed()
				if job == "undo" || strings.HasPrefix(job, "update") {
					s.tags["nginx"] = digest("b")
					s.bad[digest("b")] = job == "update bad"
					_, _ = s.m.Update(ctx, "web")
					want = append(want, digest("b"))
				}
				switch job {
				case "undo":
					_ = s.work(0)
					if _, err := s.m.Undo(ctx, "web"); err != nil {
						t.Fatal(err)
					}
					want = []string{digest("a")}
					s.bad[digest("b")] = true // whoever starts it once more spoils the data
				case "move":
					pool = "big"
					_, _ = s.m.Move(ctx, "web", "big")
				case "remove":
					_ = s.m.Remove(ctx, "web", true)
				}
			}
			err := s.work(cut)
			through := !errors.Is(err, errPower)
			s.boot()
			if s.job != "" {
				_ = s.work(0)
			}
			s.m.Tidy(ctx)
			name := fmt.Sprintf("%s, cut at %d", job, cut)
			if job == "remove" {
				if _, err := s.m.Load("web"); err == nil {
					t.Errorf("%s: it is there", name)
				}
				s.tidy()
			} else {
				a := s.app()
				if a.Phase != "" || a.Pool != pool || !slices.Contains(want, a.Services[0].Digest) || s.read(pool) != "from the image" {
					t.Errorf("%s: %+v, data %q", name, a, s.read(pool))
				}
				var left []string
				if len(a.Before) > 0 {
					left = append(left, pool+"/.before-web")
				}
				s.tidy(append(left, pool+"/web")...)
			}
			if t.Failed() {
				t.Fatalf("%s\n%s", name, strings.Join(s.calls, "\n"))
			}
			if through {
				break
			}
			if cut > 60 {
				t.Fatal("never through")
			}
		}
	}
}

func TestMoveRemoveAdopt(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.installed()
	if _, err := s.m.Move(ctx, "web", "tank"); err == nil {
		t.Error("to where it is")
	}
	if _, err := s.m.Move(ctx, "web", "big"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.m.Update(ctx, "web"); err == nil {
		t.Error("two jobs at once")
	}
	if err := s.work(0); err != nil || s.app().Pool != "big" || s.read("big") != "from the image" {
		t.Fatal(err, s.app())
	}
	s.tidy("big/web")
	if err := s.m.Remove(ctx, "web", false); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err != nil {
		t.Fatal(err)
	}
	s.tidy("big/web")
	for _, d := range []string{s.m.Render.Units, s.m.Render.Quadlets, s.m.Render.State} {
		if n, _ := os.ReadDir(d); len(n) > 0 {
			t.Errorf("%s: %v", d, n)
		}
	}
	left := s.m.Leftovers()
	if len(left) != 1 || left[0].Title != "Web" || left[0].Pool != "big" {
		t.Fatalf("%+v", left)
	}
	if _, err := s.m.Adopt(ctx, "big", "web"); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err != nil {
		t.Fatal(err)
	}
	if p, _ := s.m.Secrets("web"); p["main/P"] != "x" || s.read("big") != "from the image" || len(s.m.Leftovers()) > 0 {
		t.Error("it is another app", p)
	}
}

func TestPowerAndSet(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	a := s.installed().Hide()
	if _, err := s.m.Power(ctx, "web", false); err != nil || s.m.List(ctx)[0].Status.State != "stopped" {
		t.Error(err)
	}
	// A change of a stopped app does not start it, and the password stays.
	a.Services[0].Memory = 1 << 30
	a.Services[0].Mounts = append(a.Services[0].Mounts, Mount{Folder: filepath.Join(s.m.Roots.Media, "Old"), Target: "/old"})
	if _, err := s.m.Set(ctx, a, false); wasRefused(err) != "password_needed" {
		t.Error("the password went into another container", err)
	}
	if _, err := s.m.Set(ctx, a, true); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err != nil {
		t.Fatal(err)
	}
	if b := s.app(); !b.Stopped || b.Services[0].Env[0].Value != "x" || b.Services[0].Memory != 1<<30 || len(s.units) > 0 {
		t.Errorf("%+v %v", b, s.units)
	}
	if _, err := s.m.Power(ctx, "web", true); err != nil || s.m.List(ctx)[0].Status.State != "running" {
		t.Error(err)
	}
	// A link in place of a folder.
	link := filepath.Join(s.m.Roots.Media, "link")
	_ = os.Symlink("/etc", link)
	a.Services[0].Mounts[1].Folder = link
	var inv *Invalid
	if _, err := s.m.Set(ctx, a, true); !errors.As(err, &inv) || inv.Problems[0].Code != "folder_gone" {
		t.Error(err)
	}
	s.away["tank"] = true
	if st := s.m.List(ctx)[0].Status.State; st != "away" {
		t.Error(st)
	}
}

func TestLogsArePlain(t *testing.T) {
	s := newSystem(t)
	s.installed()
	l, err := s.m.Logs(context.Background(), "web", "", 10)
	if err != nil || len(l) != 1 || l[0].Text != "no luck" || l[0].Service != "main" || l[0].At.Unix() != 1 {
		t.Errorf("%+v, %v", l, err)
	}
	if _, err := s.m.Logs(context.Background(), "web", "--root=/", 10); err == nil {
		t.Error("a service that is not there")
	}
}

func wasRefused(err error) string {
	var r *Refused
	if errors.As(err, &r) {
		return r.Code
	}
	return ""
}

// A disk from another computer: links, pipes and wishes in its records.
func TestForeignDisk(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	films := filepath.Join(s.m.Render.Pools, "tank/media/Films")
	a := good()
	a.Services[0].GPU = true
	a.Services[0].Mounts = []Mount{{Data: "data", Target: "/data"}, {Folder: films, Target: "/films", Write: true}}
	if _, err := s.m.Install(ctx, a); err != nil {
		t.Fatal(err)
	}
	_ = s.work(0)
	_ = s.m.Remove(ctx, "web", false)
	_ = s.work(0)
	// Here again: everything as it was.
	got, err := s.m.Adopt(ctx, "tank", "web")
	if err != nil || len(got.Folders()) != 1 || !got.Services[0].GPU || got.Stopped || len(got.LeftOut) > 0 {
		t.Fatalf("%+v %v", got, err)
	}
	_ = s.work(0)
	_ = s.m.Remove(ctx, "web", false)
	_ = s.work(0)
	// On another computer: nothing that was not given there.
	s.m.Machine = "there"
	if l := s.m.Leftovers(); len(l) != 1 || l[0].Here || !slices.Equal(l[0].Images, []string{"nginx"}) {
		t.Fatalf("%+v", l)
	}
	got, err = s.m.Adopt(ctx, "tank", "web")
	if err != nil || len(got.Folders()) > 0 || got.Services[0].GPU || !got.Stopped || !slices.Equal(got.LeftOut, []string{films}) {
		t.Fatalf("%+v %v", got, err)
	}
	if err := s.work(0); err != nil || len(s.units) > 0 || len(s.app().LeftOut) != 1 {
		t.Fatal(err, s.units, s.app())
	}
	_ = s.m.Remove(ctx, "web", false)
	_ = s.work(0)
	// Its data is a link to the files of people.
	data := filepath.Join(s.m.Render.Dir("tank", "web"), "data")
	_ = os.RemoveAll(data)
	_ = os.Symlink(films, data)
	if _, err := s.m.Adopt(ctx, "tank", "web"); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err == nil || !strings.Contains(err.Error(), "not a folder") {
		t.Error("a link in place of the data:", err)
	}
	_ = s.m.Remove(ctx, "web", false)
	_ = s.work(0)
	// A pipe as the record would hold everybody up.
	rec := filepath.Join(s.m.Render.Dir("tank", "web"), recordName)
	_ = os.Remove(rec)
	if err := syscall.Mkfifo(rec, 0o600); err != nil {
		t.Fatal(err)
	}
	if l := s.m.Leftovers(); len(l) > 0 {
		t.Error(l)
	}
	// "apps" itself is a link.
	victim := filepath.Join(t.TempDir(), "etc")
	_ = os.Mkdir(victim, 0o755)
	_ = os.Symlink(victim, filepath.Join(s.m.Render.Pools, "big", "apps"))
	b := good()
	b.Title, b.Pool = "Other", "big"
	if _, err := s.m.Install(ctx, b); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err == nil {
		t.Error("installed through a link")
	}
	if fi, _ := os.Stat(victim); fi.Mode().Perm() != 0o755 {
		t.Error("the rights of a folder behind the link were changed")
	}
}

func TestNestedSubvolumes(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.installed()
	s.nested = true
	s.tags["nginx"] = digest("b")
	_, _ = s.m.Update(ctx, "web")
	if err := s.work(0); err == nil || s.app().Services[0].Digest != digest("a") || !s.units[s.app().ServiceUnit("main")] {
		t.Error("an update that could not be undone as a whole:", err, s.app())
	}
	_ = s.m.Remove(ctx, "web", true)
	if err := s.work(0); err != nil {
		t.Error(err)
	}
	s.tidy()
}

// The power goes between the snapshot and the record, and then there is no
// network: an old version must not meet newer data.
func TestBeforeBelongsToItsSnapshot(t *testing.T) {
	ctx := context.Background()
	for cut := 1; cut < 40; cut++ {
		s := newSystem(t)
		s.installed()
		first := filepath.Join(s.m.Render.Dir("tank", "web"), "data", "first")
		s.tags["nginx"] = digest("b")
		_, _ = s.m.Update(ctx, "web")
		_ = s.work(0)
		_ = os.WriteFile(first, []byte("data of b"), 0o644)
		s.tags["nginx"] = digest("c")
		_, _ = s.m.Update(ctx, "web")
		if s.work(cut) != errPower { //nolint:errorlint // the very value
			break
		}
		s.offline = true
		s.boot()
		if s.job != "" {
			_ = s.work(0)
		}
		if a := s.app(); len(a.Before) > 0 {
			if _, err := s.m.Undo(ctx, "web"); err != nil {
				t.Fatal(err)
			}
			if err := s.work(0); err != nil {
				t.Fatalf("cut at %d: %v", cut, err)
			}
			a = s.app()
			if d := s.read("tank"); (a.Services[0].Digest == digest("a")) != (d == "from the image") {
				t.Fatalf("cut at %d: %s with %q", cut, a.Services[0].Digest, d)
			}
		}
	}
}

func TestUndoOnAFullPool(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.installed()
	s.tags["nginx"] = digest("b")
	_, _ = s.m.Update(ctx, "web")
	_ = s.work(0)
	_ = os.WriteFile(filepath.Join(s.m.Render.Dir("tank", "web"), "data", "first"), []byte("new"), 0o644)
	s.full = true
	_, _ = s.m.Undo(ctx, "web")
	if err := s.work(0); err == nil {
		t.Error("no error")
	}
	a := s.app()
	if a.Error != ErrNoRoom || s.read("tank") != "new" || len(a.Before) == 0 || !s.units[a.ServiceUnit("main")] {
		t.Errorf("%+v %q", a, s.read("tank"))
	}
	s.full = false
	_, _ = s.m.Undo(ctx, "web")
	if err := s.work(0); err != nil || s.read("tank") != "from the image" {
		t.Error(err, s.read("tank"))
	}
	// The data is gone: an app that had some does not begin anew.
	_ = os.RemoveAll(s.m.Render.Dir("tank", "web"))
	if _, err := s.m.Set(ctx, s.app().Hide(), false); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err == nil || realDir(s.m.Render.Dir("tank", "web")) {
		t.Error("it starts empty:", err)
	}
}

func TestMoveThatDoesNotWorkOut(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.installed()
	_, _ = s.m.Move(ctx, "web", "big")
	s.bad[digest("a")] = true
	_ = s.work(0)
	if a := s.app(); a.Pool != "tank" || a.Error != ErrStayed || a.MoveFrom != "" {
		t.Errorf("%+v", a)
	}
	s.tidy("tank/web")
}

func TestChangeThatCannotBeFetched(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.installed()
	a := s.app().Hide()
	a.Services[0].Image = "typo"
	if _, err := s.m.Set(ctx, a, true); err != nil {
		t.Fatal(err)
	}
	if err := s.work(0); err == nil {
		t.Error("no error")
	}
	s.m.Tidy(ctx)
	if b := s.app(); b.Services[0].Image != "nginx" || b.Services[0].Digest != digest("a") || b.Error != ErrImage || b.Services[0].Env[0].Value != "x" {
		t.Errorf("%+v", b)
	}
	// A password under another name would be lost.
	a = s.app().Hide()
	a.Services[0].Name = "renamed"
	var inv *Invalid
	if _, err := s.m.Set(ctx, a, true); !errors.As(err, &inv) || inv.Problems[0].Code != "password_missing" {
		t.Error(err)
	}
	// Full system disk: a change without new images needs no room there.
	s.room = 0
	a = s.app().Hide()
	a.Services[0].Memory = 1 << 30
	if _, err := s.m.Set(ctx, a, false); err != nil {
		t.Fatal(err)
	}
}

func TestStopWhileItFetches(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	a := s.installed()
	s.tags["nginx"] = digest("b")
	_, _ = s.m.Update(ctx, "web")
	if _, err := s.m.Cancel(ctx, "web"); wasRefused(err) != "busy" {
		t.Error("nothing is fetched yet:", err)
	}
	if err := s.work(2); !errors.Is(err, errPower) { // at the pull
		t.Fatal(err)
	}
	if s.app().Step != stepFetch {
		t.Fatalf("%+v", s.app().State)
	}
	got, err := s.m.Cancel(ctx, "web")
	if err != nil || got.Phase != "" || got.Services[0].Digest != a.Services[0].Digest {
		t.Errorf("%+v %v", got, err)
	}
	if err := s.work(0); err != nil || s.app().Services[0].Digest != digest("a") {
		t.Error("the job goes on", err)
	}
	// Another app needs the image that is being fetched.
	_, _ = s.m.Update(ctx, "web")
	_ = s.work(2)
	s.calls = nil
	s.m.dropImages(ctx, []string{"docker.io/library/nginx@" + digest("b"), "docker.io/library/nginx@" + digest("c")})
	if len(s.calls) != 1 || !strings.Contains(s.calls[0], digest("c")) {
		t.Error(s.calls)
	}
	if err := s.m.Remove(ctx, "web", true); err != nil {
		t.Error("not removed while it fetches:", err)
	}
	s.away["tank"] = true
	if err := s.work(0); err == nil || s.app().Error != ErrPoolAway {
		t.Error("removed without its data:", err)
	}
}

func TestJobThatDoesNotBegin(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.installed()
	begin := s.m.Background
	s.m.Background = func(context.Context, string, string, ...string) error { return errors.New("no") }
	if _, err := s.m.Update(ctx, "web"); err == nil || s.app().Phase != "" || s.app().Error != ErrFailed {
		t.Error(err, s.app().State)
	}
	s.m.Background = begin
	// A job that was killed goes on when somebody looks.
	_, _ = s.m.Update(ctx, "web")
	s.job = ""
	s.m.List(ctx)
	if s.job != "" {
		t.Error("begun twice")
	}
	_, _ = s.m.change("web", func(a *App) error { a.Since = a.Since.Add(-time.Hour); return nil })
	if s.m.List(ctx); s.job != "web" {
		t.Error("it stays busy")
	}
}

func TestPoolGoesAndComesUnderAnotherName(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.tags["typo"] = ""
	films := filepath.Join(s.m.Render.Pools, "tank/media/Films")
	a := good()
	a.Pool, a.Services[0].Mounts = "big", []Mount{{Folder: films, Target: "/films"}}
	if _, err := s.m.Install(ctx, a); err != nil {
		t.Fatal(err)
	}
	_ = s.work(0)
	b := good()
	b.Title, b.Pool, b.Services[0].Image = "Never", "tank", "typo"
	if _, err := s.m.Install(ctx, b); err != nil {
		t.Fatal(err)
	}
	_ = s.work(0)
	if _, err := s.m.OffPool(ctx, "tank"); err != nil {
		t.Error("an app that was never installed holds the pool:", err)
	}
	s.away["tank"] = true
	_ = os.Rename(filepath.Join(s.m.Render.Pools, "tank"), filepath.Join(s.m.Render.Pools, "tank2"))
	s.m.PoolBack(ctx, "tank2", "tank")
	if f := s.app().Folders(); len(f) != 1 || !strings.Contains(f[0], "/tank2/media/Films") || !s.units[s.app().ServiceUnit("main")] {
		t.Error(f, s.units)
	}
}

func TestNewerStaysWhenNobodyAnswers(t *testing.T) {
	s := newSystem(t)
	s.installed()
	s.tags["nginx"] = digest("b")
	s.m.LookForNewer(context.Background())
	s.offline = true
	s.m.LookForNewer(context.Background())
	if !s.app().Newer {
		t.Error("forgotten")
	}
}

// "user: 1000:1000" in a file: that user has to be able to write the new data.
func TestNewDataIsOfTheUserOfTheFile(t *testing.T) {
	s := newSystem(t)
	dir := t.TempDir()
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	asked := ""
	s.m.Owner = func(uid, gid int) (int, int) {
		asked = fmt.Sprintf("%d:%d", uid, gid)
		return os.Getuid(), os.Getgid()
	}
	service := func(name, user string, readOnly bool) Service {
		return Service{Name: name, Image: "nginx", Digest: digest("a"), User: user, Mounts: []Mount{{Data: "x", Target: "/none", Write: !readOnly, ReadOnly: readOnly}}}
	}
	for i, c := range []struct {
		services []Service
		want     string
	}{
		{[]Service{service("a", "1000:1001", false)}, "1000:1001"},
		{[]Service{service("a", "472", false)}, "472:0"},
		{[]Service{service("a", "", false)}, "0:0"},
		{[]Service{service("a", "node", false)}, "0:0"},
		{[]Service{service("a", "7", true), service("b", "8:9", false)}, "8:9"},
	} {
		if err := s.m.seed(context.Background(), App{Services: c.services}, "x", root, fmt.Sprint("d", i)); err != nil || asked != c.want {
			t.Errorf("%d: %s, want %s, %v", i, asked, c.want, err)
		}
	}
}
