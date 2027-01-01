// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
)

const (
	edKey  = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
	edHash = "SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU"
)

func other() Spec {
	s := usb()
	s.Kind, s.Disk, s.Folder, s.Host, s.User, s.Path, s.HostKey = KindSFTP, "", "", "nas.lan", "backup", "kinolune/nas", edKey
	return s
}

func TestSFTPSpec(t *testing.T) {
	for name, f := range map[string]func(*Spec){
		"name": func(*Spec) {}, "address": func(s *Spec) { s.Host = "192.0.2.4" }, "ipv6": func(s *Spec) { s.Host = "2001:db8::1" },
		"port": func(s *Spec) { s.Port = 2222 }, "from the root": func(s *Spec) { s.Path = "/volume1/copies" },
	} {
		s := other()
		f(&s)
		if err := s.Check(); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
	for name, f := range map[string]func(*Spec){
		"option as host": func(s *Spec) { s.Host = "-oProxyCommand=x" }, "host with user": func(s *Spec) { s.Host = "a@b" }, "host with space": func(s *Spec) { s.Host = "a b" },
		"no host": func(s *Spec) { s.Host = "" }, "port": func(s *Spec) { s.Port = 70000 },
		"no user": func(s *Spec) { s.User = "" }, "option as user": func(s *Spec) { s.User = "-l" }, "user": func(s *Spec) { s.User = "a b" },
		"folder up": func(s *Spec) { s.Path = "../x" }, "folder up from root": func(s *Spec) { s.Path = "/a/../b" }, "root": func(s *Spec) { s.Path = "/" }, "no folder": func(s *Spec) { s.Path = "" },
		"no key": func(s *Spec) { s.HostKey = "" }, "two lines": func(s *Spec) { s.HostKey += "\n* " + edKey }, "options": func(s *Spec) { s.HostKey = "@cert-authority " + edKey },
		"key of another type": func(s *Spec) { s.HostKey = strings.Replace(edKey, "ssh-ed25519", "ssh-rsa", 1) },
	} {
		s := other()
		f(&s)
		if err := s.Check(); !errors.Is(err, ErrInvalid) {
			t.Errorf("%s accepted: %v", name, err)
		}
	}
	for p, want := range map[string]string{"kinolune/nas": "sftp://backup@nas.lan:22/kinolune/nas", "/volume1/x": "sftp://backup@nas.lan:22//volume1/x"} {
		s := other()
		s.Path = p
		if got := (&Manager{}).repository(Target{Spec: s}); got != want {
			t.Errorf("%s: %s", p, got)
		}
	}
}

func TestFingerprint(t *testing.T) {
	got, err := fingerprint(edKey)
	if err != nil || got != edHash {
		t.Fatalf("%s %v", got, err)
	}
}

func TestSSHErrors(t *testing.T) {
	for text, want := range map[string]string{
		"backup@nas: Permission denied (publickey,password).":                                 FailAuth,
		"Permission denied, please try again.":                                                FailAuth,
		"Host key verification failed.":                                                       FailHostKey,
		"ssh: Could not resolve hostname nas.lan: Name or service not known":                  FailNetwork,
		"ssh: connect to host nas.lan port 22: Connection timed out":                          FailNetwork,
		"@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed.": FailHostKey,
		"kex_exchange_identification: Connection closed by remote host":                       FailNetwork,
		"This account is currently not available.":                                            FailOther,
		"mkdir: cannot create directory '.ssh': Permission denied":                            FailOther,
	} {
		// Exit codes of ssh are not those of restic.
		for _, exit := range []int{1, 3, 10, 12, 255} {
			if got := ErrorCode(&ResticError{Program: "ssh", Exit: exit, Text: text}); got != want {
				t.Errorf("%q (%d): %s, want %s", text, exit, got, want)
			}
		}
	}
}

// fakeSSH answers for the programs of OpenSSH and remembers the calls.
type fakeSSH struct {
	calls [][]string
	env   []string
	fail  map[string]error
	scan  string
	pass  string
}

func (f *fakeSSH) run(_ context.Context, env []string, _, name string, args ...string) (string, error) {
	f.calls = append(f.calls, append([]string{name}, args...))
	switch name {
	case "ssh-keyscan":
		return f.scan, nil
	case "ssh-keygen":
		p := args[len(args)-1]
		return "", errors.Join(os.WriteFile(p, []byte("private"), 0o600), os.WriteFile(p+".pub", []byte("ssh-ed25519 OURS kinolune-backup\n"), 0o644))
	case "ssh":
		f.env = env
		for _, e := range env {
			if p, ok := strings.CutPrefix(e, askpassEnv+"="); ok {
				b, _ := os.ReadFile(p)
				f.pass = string(b)
			}
		}
	}
	return "", f.fail[name]
}

func TestLookAt(t *testing.T) {
	f := &fakeSSH{scan: "# nas.lan:22 SSH-2.0\nnas.lan ssh-rsa " + strings.Repeat("A", 80) + "\nnas.lan " + edKey + "\n"}
	m := &Manager{Dir: t.TempDir(), RunDir: t.TempDir(), SSH: f.run}
	for range 2 { // our key is made once
		h, err := m.LookAt(context.Background(), "nas.lan", 0)
		if err != nil || h.HostKey != edKey || h.Fingerprint != edHash || h.PublicKey != "ssh-ed25519 OURS kinolune-backup" {
			t.Fatalf("%+v %v", h, err)
		}
	}
	if len(f.calls) != 3 {
		t.Fatalf("%v", f.calls)
	}
	f.scan = ""
	if _, err := m.LookAt(context.Background(), "nas.lan", 22); ErrorCode(err) != FailNetwork {
		t.Fatal(err)
	}
	if _, err := m.LookAt(context.Background(), "-oX", 22); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
}

// The password goes through a file that is gone afterwards, never through
// arguments; without one nothing is changed over there.
func TestSFTPEnter(t *testing.T) {
	f := &fakeSSH{fail: map[string]error{}}
	m := &Manager{Dir: t.TempDir(), RunDir: t.TempDir(), SSH: f.run, Askpass: "/askpass"}
	tg := Target{ID: "a1", Spec: other()}
	warn, err := m.sftpEnter(context.Background(), tg, Secret{Password: "pass word"})
	if err != nil || !slices.Equal(warn, []string{WarnCanDeleteAll}) || f.pass != "pass word\n" {
		t.Fatalf("%v %v %q", warn, err, f.pass)
	}
	for _, c := range f.calls {
		if strings.Contains(strings.Join(c, " "), "pass word") {
			t.Fatalf("the password is an argument: %v", c)
		}
		if c[0] != "ssh-keygen" && !slices.Contains(c, "StrictHostKeyChecking=yes") {
			t.Fatalf("any machine is accepted: %v", c)
		}
	}
	if left, _ := filepath.Glob(m.RunDir + "/key-*"); len(left) != 0 {
		t.Fatalf("left behind: %v", left)
	}
	b, _ := os.ReadFile(m.Dir + "/ssh/known-a1")
	if string(b) != hostAlias+" "+edKey+"\n" {
		t.Fatalf("%q", b)
	}
	f.calls = nil
	if _, err := m.sftpEnter(context.Background(), tg, Secret{}); err != nil || slices.ContainsFunc(f.calls, func(c []string) bool { return c[0] == "ssh" }) {
		t.Fatalf("%v %v", err, f.calls)
	}
	f.fail["ssh"] = &ResticError{Program: "ssh", Exit: 1, Text: "This account is currently not available."}
	if _, err := m.sftpEnter(context.Background(), tg, Secret{Password: "x"}); ErrorCode(err) != FailNoShell {
		t.Fatal(err)
	}
	f.fail = map[string]error{"sftp": &ResticError{Program: "sftp", Exit: 255, Text: "Permission denied (publickey)."}}
	f.calls = nil
	if _, err := m.sftpEnter(context.Background(), tg, Secret{}); ErrorCode(err) != FailAuth || len(f.calls) != 1 {
		t.Fatalf("%v %v", err, f.calls)
	}
}

func TestSFTPArgs(t *testing.T) {
	rest, args := sftpArgs([]string{"A=1", sftpArgsEnv + "=-F none -i /k", "B=2"})
	if !slices.Equal(rest, []string{"A=1", "B=2"}) || !slices.Equal(args, []string{"-o", "sftp.args=-F none -i /k"}) {
		t.Fatal(rest, args)
	}
}

// realSFTP: ALPHA_SFTP_TEST="host port user password" is a real sshd
// (tests/backup-container.sh); the folder "small" is a disk of 100 MB there.
func realSFTP(t *testing.T, n *nas) (Spec, Secret) {
	t.Helper()
	f := strings.Fields(os.Getenv("ALPHA_SFTP_TEST"))
	if len(f) != 4 {
		t.Skip("ALPHA_SFTP_TEST is not set")
	}
	port, _ := strconv.Atoi(f[1])
	h, err := n.LookAt(context.Background(), f[0], port)
	if err != nil {
		t.Fatal(err)
	}
	s := other()
	s.Host, s.Port, s.User, s.Path, s.HostKey = f[0], port, f[2], "copies/test-"+newID(), h.HostKey
	return s, Secret{Password: f[3]}
}

func TestSFTPLife(t *testing.T) {
	lifeOf(t, func(n *nas) (Spec, Secret) { return realSFTP(t, n) })
}

func TestSFTPFailures(t *testing.T) {
	ctx := context.Background()
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	s, sec := realSFTP(t, n)
	s.Path = "small/" + s.Path
	if _, _, err := n.Create(ctx, s, Secret{}); ErrorCode(err) != FailAuth {
		t.Fatalf("without our key: %v", err)
	}
	if _, _, err := n.Create(ctx, s, Secret{Password: "wrong"}); ErrorCode(err) != FailAuth {
		t.Fatalf("a wrong password: %v", err)
	}
	v, key, err := n.Create(ctx, s, sec)
	if err != nil {
		t.Fatal(err)
	}
	if out, err := exec.Command("grep", "-rlF", sec.Password, n.Dir, n.RunDir).CombinedOutput(); err == nil {
		t.Fatalf("the password is kept in %s", out)
	}
	if err := n.Confirm(ctx, v.ID, key[30:]); err != nil {
		t.Fatal(err)
	}
	if st := n.job(t, v.ID); len(st.Copies) != 1 {
		t.Fatalf("%+v", st)
	}
	// Another machine at that address gets nothing, the password included.
	tg, _ := n.Target(v.ID)
	good := tg.HostKey
	tg.HostKey = edKey
	if err := n.saveTarget(tg); err != nil {
		t.Fatal(err)
	}
	if err := n.Job(ctx, v.ID); ErrorCode(err) != FailHostKey {
		t.Fatalf("another machine: %v", err)
	}
	stranger := s
	stranger.HostKey, stranger.Path = edKey, s.Path+"-b"
	if _, _, err := n.Create(ctx, stranger, sec); ErrorCode(err) != FailHostKey {
		t.Fatalf("a password for another machine: %v", err)
	}
	tg.HostKey = good
	if err := n.saveTarget(tg); err != nil {
		t.Fatal(err)
	}
	// No room over there: the earlier copy stays.
	put(t, n.lab.Paths.Pools+"/tank/photos/huge.bin", 1000, 980, 200<<20)
	if err := n.Job(ctx, v.ID); ErrorCode(err) != FailFull {
		t.Fatalf("a full disk: %v", err)
	}
	if st := n.status(v.ID); len(st.Copies) != 1 {
		t.Fatalf("%+v", st)
	}
}
