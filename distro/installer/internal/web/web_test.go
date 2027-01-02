// SPDX-License-Identifier: MPL-2.0

package web

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
	"github.com/DenisHumen/kinolune/distro/installer/internal/disks"
	"github.com/DenisHumen/kinolune/distro/installer/internal/install"
	"github.com/DenisHumen/kinolune/distro/installer/internal/tui"
)

const hash = "$y$j9T$7nVyZ3WBHdkfQ8WaD9Xgd.$Dn3Cl9mI6/ybf8z7FNnUW2ePrCVc6kB8BDu7Rbq3wf4"

type fakeEnv struct {
	tui.Env
	fixture string
	noTPM   bool
	mutate  func([]disks.Disk) []disks.Disk
	install func(a *answers.Answers, w io.Writer) (string, error)
}

func (f *fakeEnv) Disks() ([]disks.Disk, error) {
	list, err := disks.Probe(disks.Dir("../disks/testdata/"+f.fixture), disks.Options{})
	if f.mutate != nil {
		list = f.mutate(list)
	}
	return list, err
}

func (f *fakeEnv) TPM() bool { return !f.noTPM }

func (f *fakeEnv) Interfaces() []tui.Iface {
	return []tui.Iface{{Name: "enp1s0", MAC: "52:54:00:12:34:56", Carrier: true}, {Name: "enp2s0", MAC: "52:54:00:12:34:57"}}
}

func (f *fakeEnv) Install(_ context.Context, a *answers.Answers, w io.Writer) (string, error) {
	return f.install(a, w)
}

type client struct {
	t *testing.T
	h http.Handler
	c *http.Cookie
}

// do returns the status and the answer.
func (c *client) do(method, path string, body any, headers ...string) (int, map[string]any) {
	c.t.Helper()
	var r *http.Request
	if body == nil {
		r = httptest.NewRequest(method, path, nil)
	} else {
		b, _ := json.Marshal(body)
		r = httptest.NewRequest(method, path, bytes.NewReader(b))
	}
	if method == http.MethodPost {
		r.Header.Set("Content-Type", "application/json")
	}
	for i := 0; i < len(headers); i += 2 {
		r.Header.Set(headers[i], headers[i+1])
	}
	if c.c != nil {
		r.AddCookie(c.c)
	}
	w := httptest.NewRecorder()
	c.h.ServeHTTP(w, r)
	for _, k := range w.Result().Cookies() {
		if !k.HttpOnly || !k.Secure || k.SameSite != http.SameSiteStrictMode {
			c.t.Errorf("cookie: %v", k)
		}
		c.c = k
	}
	out := map[string]any{}
	_ = json.Unmarshal(w.Body.Bytes(), &out)
	return w.Code, out
}

func (c *client) wait(phase Phase) map[string]any {
	c.t.Helper()
	for range 200 {
		if _, s := c.do("GET", "/api/status", nil); s["phase"] == string(phase) {
			return s
		}
		time.Sleep(5 * time.Millisecond)
	}
	c.t.Fatalf("never %s", phase)
	return nil
}

func ok(t *testing.T, what string, code, want int, out map[string]any) {
	t.Helper()
	if code != want {
		t.Fatalf("%s: %d, want %d: %v", what, code, want, out)
	}
}

func form(t *testing.T, c *client, disk string) map[string]any {
	t.Helper()
	code, m := c.do("GET", "/api/machine?lang=uk", nil)
	ok(t, "machine", code, 200, m)
	f := m["defaults"].(map[string]any)
	for _, d := range m["disks"].([]any) {
		if x := d.(map[string]any); x["name"] == disk {
			f["disk"] = x["id"]
		}
	}
	f["lang"], f["password"], f["again"], f["confirm"] = "uk", "a good password", "a good password", disk
	return f
}

// BUG-965: the page says first that Kinolune OS with files is on the disk.
func TestInstalledKinoluneIsSaidPlainly(t *testing.T) {
	c := &client{t: t, h: New(&fakeEnv{fixture: "02-mdadm-reinstall"}, Options{PIN: "123456"}).Handler()}
	c.do("POST", "/api/login", map[string]string{"pin": "123456"})
	code, m := c.do("GET", "/api/machine?lang=ru", nil)
	ok(t, "machine", code, 200, m)
	for _, d := range m["disks"].([]any) {
		if x := d.(map[string]any); x["name"] == "nvme0n1" {
			if f := x["findings"].([]any); len(f) == 0 || !strings.HasPrefix(f[0].(string), "Здесь уже стоит Kinolune OS с вашими файлами.") {
				t.Errorf("findings: %v", f)
			}
			return
		}
	}
	t.Error("no nvme0n1")
}

// Without the PIN there is nothing but the page itself and its texts.
func TestNobodyWithoutPIN(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	env := &fakeEnv{fixture: "05-windows-desktop", install: func(*answers.Answers, io.Writer) (string, error) {
		t.Error("installed")
		return "", nil
	}}
	power := false
	s := New(env, Options{PIN: "012345", Now: func() time.Time { return now }, Power: func(string) { power = true }})
	c := &client{t: t, h: s.Handler()}
	for _, r := range [][2]string{{"GET", "/api/machine"}, {"GET", "/api/status"}, {"GET", "/api/answers"},
		{"POST", "/api/check"}, {"POST", "/api/install"}, {"POST", "/api/power"}} {
		body := any(nil)
		if r[0] == "POST" {
			body = map[string]string{"action": "reboot"}
		}
		if code, out := c.do(r[0], r[1], body); code != 401 {
			t.Errorf("%s %s: %d %v", r[0], r[1], code, out)
		}
	}
	c.c = &http.Cookie{Name: cookieName, Value: ""}
	if code, _ := c.do("GET", "/api/status", nil); code != 401 {
		t.Errorf("an empty session: %d", code)
	}
	c.c = nil
	code, hello := c.do("GET", "/api/hello?lang=ru", nil)
	if b, _ := json.Marshal(hello); code != 200 || strings.Contains(string(b), "012345") || hello["signed_in"] != false {
		t.Errorf("hello: %d %s", code, b)
	}
	for _, p := range []string{"/", "/app.js", "/app.css", "/tokens.css", "/icon.svg"} {
		if code, _ := c.do("GET", p, nil); code != 200 {
			t.Errorf("%s: %d", p, code)
		}
	}

	for i := range maxTries {
		if code, _ := c.do("POST", "/api/login", map[string]string{"pin": "999999"}); code != 401 {
			t.Fatalf("wrong PIN %d: %d", i, code)
		}
	}
	// Now even the right one waits, whoever asks.
	code, out := c.do("POST", "/api/login", map[string]string{"pin": "012345"})
	if code != 429 || out["seconds"].(float64) < 59 {
		t.Fatalf("after %d wrong PINs: %d %v", maxTries, code, out)
	}
	now = now.Add(lockTime)
	code, out = c.do("POST", "/api/login", map[string]string{"pin": "012 345"})
	ok(t, "the right PIN", code, 200, out)
	code, out = c.do("GET", "/api/status", nil)
	ok(t, "status", code, 200, out)
	if s.SetPIN("999999") {
		t.Error("the PIN changed under somebody who is in")
	}

	// Another site presses the button of a person who is in.
	for _, h := range [][]string{{"Origin", "https://evil.example"}, {"Origin", "null"}, {"Content-Type", "text/plain"}} {
		if code, _ := c.do("POST", "/api/power", map[string]string{"action": "reboot"}, h...); code != 403 && code != 415 {
			t.Errorf("%v: %d", h, code)
		}
	}
	if power {
		t.Error("rebooted")
	}
	code, _ = c.do("POST", "/api/power", map[string]string{"action": "reboot"}, "Origin", "https://example.com")
	if code != 202 || !power {
		t.Errorf("reboot: %d %v", code, power)
	}
	if code, _ := c.do("POST", "/api/power", map[string]string{"action": "menu"}); code != 400 {
		t.Errorf("an unknown action: %d", code)
	}
}

func TestInstall(t *testing.T) {
	state := filepath.Join(t.TempDir(), "live", "web.json")
	release := make(chan error)
	var got *answers.Answers
	env := &fakeEnv{fixture: "05-windows-desktop"}
	env.install = func(a *answers.Answers, w io.Writer) (string, error) {
		got = a
		fmt.Fprintln(w, "==> Partitioning")
		p := w.(tui.ProgressSink)
		p.Progress(install.Event{Kind: install.EventStart, Step: install.StepPartition, Total: 2})
		p.Progress(install.Event{At: 10, Kind: install.EventProgress, Step: install.StepPartition, Done: 1, Total: 2})
		err := <-release
		if err != nil {
			p.Progress(install.Event{At: 20, Kind: install.EventFail, Step: install.StepPartition, Error: err.Error()})
			return "", err
		}
		return hash, nil
	}
	pinned := 0
	s := New(env, Options{PIN: "123456", StateFile: state, Installed: func() { pinned++ },
		Base: &answers.Answers{KernelArgs: []string{"console=ttyS0,115200"}}})
	c := &client{t: t, h: s.Handler()}
	told := func(want string) {
		t.Helper()
		b, err := os.ReadFile(state)
		st, _ := os.Stat(state)
		if err != nil || string(b) != want || st.Mode().Perm() != 0o600 {
			t.Errorf("state %s %v, want %s", b, err, want)
		}
	}
	told(`{"pin":"123456","phase":"ready"}`)
	code, out := c.do("POST", "/api/login", map[string]string{"pin": "123456"})
	ok(t, "login", code, 200, out)

	f := form(t, c, "nvme0n1")
	bad := func(key string, change map[string]any) {
		t.Helper()
		x := map[string]any{}
		for k, v := range f {
			x[k] = v
		}
		for k, v := range change {
			x[k] = v
		}
		code, out := c.do("POST", "/api/install", x)
		if errs, _ := out["errors"].(map[string]any); code != 422 || errs[key] == nil || len(errs) != 1 {
			t.Errorf("%v: %d %v", change, code, out)
		}
	}
	bad("confirm", map[string]any{"confirm": "sda"})
	bad("confirm", map[string]any{"confirm": ""})
	bad("disk", map[string]any{"disk": "/dev/nvme0n1"})
	bad("disk", map[string]any{"disk": ""})
	bad("password", map[string]any{"password": "short", "again": "short"})
	bad("password", map[string]any{"again": "another password"})
	bad("user", map[string]any{"user": "root"})
	bad("host", map[string]any{"hostname": "My NAS"})
	bad("net", map[string]any{"static": true, "address": "192.168.1.20", "gateway": "192.168.1.1", "dns": "192.168.1.1"})
	bad("layout", map[string]any{"data": true, "root_gib": 0})
	bad("layout", map[string]any{"data": true, "root_gib": 9000})
	if code, _ := c.do("POST", "/api/install", map[string]any{"kernel_args": "x"}); code != 400 {
		t.Errorf("an unknown field: %d", code)
	}
	if got != nil {
		t.Fatal("installed with wrong answers")
	}

	f["data"], f["root_gib"], f["port"], f["full_name"] = true, 32, "enp1s0", "Олена"
	code, out = c.do("POST", "/api/install", f)
	ok(t, "install", code, 202, out)
	st := c.wait(PhaseInstalling)
	told(`{"pin":"123456","phase":"installing"}`)
	if code, _ := c.do("POST", "/api/install", f); code != 409 {
		t.Errorf("a second installation: %d", code)
	}
	if code, _ := c.do("POST", "/api/power", map[string]string{"action": "reboot"}); code != 409 {
		t.Errorf("reboot in the middle: %d", code)
	}
	if code, _ := c.do("GET", "/api/answers", nil); code != 409 {
		t.Errorf("answers in the middle: %d", code)
	}
	release <- errors.New("no space")
	st = c.wait(PhaseFailed)
	if st["text"] != "no space" || st["busy"] != false || st["tasks"].([]any)[0].(map[string]any)["state"] != "failed" || pinned != 0 {
		t.Errorf("failed: %v", st)
	}

	code, out = c.do("POST", "/api/install", f)
	ok(t, "again", code, 202, out)
	release <- nil
	st = c.wait(PhaseDone)
	told(`{"pin":"123456","phase":"done"}`)
	if st["url"] != "https://kinolune.local" || st["user"] != "admin" || pinned != 1 {
		t.Errorf("done: %v", st)
	}
	if got.Disk.Path != "/dev/nvme0n1" || got.Disk.RootSizeGiB != 32 || got.Disk.DataPool != "media" || got.User.Password != "a good password" ||
		got.User.FullName != "Олена" || got.Network.Interface != "enp1s0" || got.Language != "uk" || len(got.KernelArgs) != 1 || got.Validate() != nil {
		t.Errorf("answers: %+v", got)
	}
	r := httptest.NewRequest("GET", "/api/answers", nil)
	r.AddCookie(c.c)
	w := httptest.NewRecorder()
	c.h.ServeHTTP(w, r)
	if b := w.Body.String(); w.Code != 200 || strings.Contains(b, "a good password") || !strings.Contains(b, hash) {
		t.Errorf("answer file: %d %s", w.Code, b)
	}
	if code, _ := c.do("POST", "/api/install", f); code != 409 {
		t.Errorf("over the new system: %d", code)
	}
}

// The disk behind the same name is another one now: nothing is erased.
func TestDiskSwapped(t *testing.T) {
	env := &fakeEnv{fixture: "05-windows-desktop", install: func(*answers.Answers, io.Writer) (string, error) {
		t.Error("installed")
		return "", nil
	}}
	c := &client{t: t, h: New(env, Options{PIN: "123456"}).Handler()}
	c.do("POST", "/api/login", map[string]string{"pin": "123456"})
	f := form(t, c, "nvme0n1")
	env.mutate = func(l []disks.Disk) []disks.Disk {
		for i := range l {
			l[i].Serial = "ANOTHER"
		}
		return l
	}
	code, out := c.do("POST", "/api/install", f)
	if errs, _ := out["errors"].(map[string]any); code != 422 || errs["disk"] == nil {
		t.Errorf("%d %v", code, out)
	}
}

func TestBIOSAndBusy(t *testing.T) {
	env := &fakeEnv{fixture: "05-windows-desktop", install: func(*answers.Answers, io.Writer) (string, error) { return "", tui.ErrBusy }}
	c := &client{t: t, h: New(env, Options{PIN: "123456", BIOS: true}).Handler()}
	c.do("POST", "/api/login", map[string]string{"pin": "123456"})
	if code, out := c.do("POST", "/api/install", form(t, c, "nvme0n1")); code != 409 || out["error"] != "bios" {
		t.Errorf("BIOS: %d %v", code, out)
	}
	c = &client{t: t, h: New(env, Options{PIN: "123456"}).Handler()}
	c.do("POST", "/api/login", map[string]string{"pin": "123456"})
	c.do("POST", "/api/install", form(t, c, "nvme0n1"))
	if s := c.wait(PhaseFailed); s["busy"] != true {
		t.Errorf("busy: %v", s)
	}
}

func TestRedirect(t *testing.T) {
	for host, want := range map[string]string{"192.168.1.20": "https://192.168.1.20/", "kinolune-setup.local:80": "https://kinolune-setup.local/", "[fe80::1]:80": "https://[fe80::1]/"} {
		r := httptest.NewRequest("GET", "/x", nil)
		r.Host = host
		w := httptest.NewRecorder()
		Redirect(w, r)
		if got := w.Header().Get("Location"); got != want {
			t.Errorf("%s: %s", host, got)
		}
	}
}

// Every text the page asks for exists, in every language.
func TestPageTexts(t *testing.T) {
	js, err := staticFiles.ReadFile("static/app.js")
	if err != nil {
		t.Fatal(err)
	}
	known := tui.Texts("uk", "")
	for k, v := range pageTexts {
		if known[k] != "" {
			t.Errorf("%s is in both lists", k)
		}
		known[k] = v[0]
		for i, s := range v {
			if s == "" || strings.Count(s, "%s") != strings.Count(v[0], "%s") {
				t.Errorf("%s, language %d: %q", k, i, s)
			}
		}
	}
	used := regexp.MustCompile(`'((?:web|disk|layout|host|user|net|sum|prog|keys|done|fail|bios|lang|desk)\.[a-z_0-9]+)'`).FindAllStringSubmatch(string(js), -1)
	if len(used) < 60 {
		t.Errorf("only %d texts found", len(used))
	}
	seen := map[string]bool{}
	for _, m := range used {
		seen[m[1]] = true
		if known[m[1]] == "" {
			t.Errorf("no text %s", m[1])
		}
	}
	inGo := map[string]bool{"web.disk_gone": true, "web.choose_disk": true, "web.confirm_wrong": true}
	for k := range pageTexts {
		if !seen[k] && !inGo[k] {
			t.Errorf("%s is not used", k)
		}
	}
}

type mounts struct {
	files map[string]string // device -> content of the PIN file
	calls []string
}

func (m *mounts) LookPath(string) bool { return true }
func (m *mounts) Run(_ context.Context, c install.Cmd) ([]byte, error) {
	m.calls = append(m.calls, c.Name+" "+strings.Join(c.Args, " "))
	file := filepath.Join(c.Args[len(c.Args)-1], PINFileName)
	if c.Name == "umount" {
		return nil, os.RemoveAll(file)
	}
	if s, ok := m.files[c.Args[len(c.Args)-2]]; ok {
		return nil, os.WriteFile(file, []byte(s), 0o600)
	}
	return nil, nil
}

func TestPINFromStick(t *testing.T) {
	part := func(p, fs string, at ...string) []disks.Partition {
		return []disks.Partition{{Path: p, FSType: fs, Mountpoints: at}}
	}
	list := []disks.Disk{
		{Transport: disks.TransportSATA, Partitions: part("/dev/sda1", "vfat")},
		{Transport: disks.TransportUSB, ExcludeReason: disks.ExcludeBootMedia, Partitions: part("/dev/sdb1", "vfat")},
		{Transport: disks.TransportUSB, Partitions: part("/dev/sdc1", "ext4")},
		{Transport: disks.TransportUSB, Partitions: part("/dev/sdd1", "vfat", "/mnt")},
		{Transport: disks.TransportUSB, Partitions: part("/dev/sde1", "exfat")},
		{Transport: disks.TransportUSB, Path: "/dev/sdf", FSType: "vfat"},
	}
	m := &mounts{files: map[string]string{"/dev/sde1": "1234\n", "/dev/sdf": "\ufeff 4821 9077\r\n"}}
	if pin := PINFromStick(context.Background(), m, list, t.TempDir()); pin != "48219077" {
		t.Errorf("PIN %q", pin)
	}
	if len(m.calls) != 4 {
		t.Errorf("opened: %q", m.calls)
	}
	for _, c := range m.calls {
		if strings.HasPrefix(c, "mount") && !strings.Contains(c, "-o ro,") {
			t.Errorf("not read-only: %s", c)
		}
	}
	if p := NewPIN(); len(p) != 6 || digits(p) != p {
		t.Errorf("random PIN %q", p)
	}
}

func TestRecoveryKey(t *testing.T) {
	const key = "cbdefghi-jklnrtuv-cbdefghi-jklnrtuv-cbdefghi-jklnrtuv-cbdefghi-vutrnlkj"
	state := filepath.Join(t.TempDir(), "web.json")
	env := &fakeEnv{fixture: "05-windows-desktop"}
	release := make(chan bool)
	env.install = func(a *answers.Answers, w io.Writer) (string, error) {
		if !a.Disk.Encrypt {
			t.Error("encrypt is lost")
		}
		w.(tui.KeySink).RecoveryKey(key)
		<-release
		return hash, nil
	}
	s := New(env, Options{PIN: "123456", StateFile: state})
	c := &client{t: t, h: s.Handler()}
	code, out := c.do("POST", "/api/login", map[string]string{"pin": "123456"})
	ok(t, "login", code, 200, out)
	f := form(t, c, "nvme0n1")
	f["encrypt"] = true

	env.noTPM = true
	code, out = c.do("POST", "/api/install", f)
	if errs, _ := out["errors"].(map[string]any); code != 422 || errs["layout"] == nil {
		t.Errorf("without a TPM: %d %v", code, out)
	}
	env.noTPM = false
	code, out = c.do("POST", "/api/install", f)
	ok(t, "install", code, 202, out)

	// Not before the end, and never without the PIN.
	if st := c.wait(PhaseInstalling); st["recovery_key"] != nil {
		t.Error("the key is told too early")
	}
	if code, _ := c.do("GET", "/api/key.txt", nil); code != 409 {
		t.Errorf("key.txt while installing: %d", code)
	}
	close(release)
	if st := c.wait(PhaseDone); st["recovery_key"] != key {
		t.Errorf("status %v", st)
	}
	stranger := &client{t: t, h: s.Handler()}
	for _, p := range []string{"/api/key.txt", "/api/key.png", "/api/status"} {
		if code, _ := stranger.do("GET", p, nil); code != 401 {
			t.Errorf("%s without the PIN: %d", p, code)
		}
		if code, _ := c.do("GET", p, nil); code != 200 {
			t.Errorf("%s: %d", p, code)
		}
	}
	if b, _ := os.ReadFile(state); bytes.Contains(b, []byte(key)) {
		t.Error("the key is in the state file")
	}
}
