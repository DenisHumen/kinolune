// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

type runFunc func(stdin, name string, args ...string) (string, error)

func (f runFunc) Run(_ context.Context, stdin, name string, args ...string) (string, error) {
	return f(stdin, name, args...)
}

const smbBrief = `{"sessions":{"7":{"username":"boris","remote_machine":"192.168.1.5","hostname":"ipv4:192.168.1.5:50432","server_id":{"pid":"4242"}},
"8":{"username":"KINO\\boris","remote_machine":"laptop","hostname":"ipv6:[fd00::5]:50433","server_id":{"pid":"4243"}},
"9":{"username":"anna","remote_machine":"10.0.0.9","hostname":"ipv4:10.0.0.9:1","server_id":{"pid":"4244"}}}}`

func TestUserFolders(t *testing.T) {
	h, r, _ := folderHelper(t)
	a := makeFolder(t, h, samba.Folder{Name: "Photos", Pool: "tank", Everyone: samba.Read, People: map[string]string{"anna": samba.Write}})
	b := makeFolder(t, h, samba.Folder{Name: "Secret", Pool: "tank", Everyone: samba.None})
	c := makeFolder(t, h, samba.Folder{Name: "Work", Pool: "tank", Everyone: samba.Write, People: map[string]string{"boris": samba.Read}})
	must(t, os.MkdirAll(filepath.Join(h.Paths.Proc, "4242"), 0o755))
	must(t, os.WriteFile(filepath.Join(h.Paths.Proc, "4242", "comm"), []byte("smbd[192.168.1]\n"), 0o644))
	r.out["smbstatus --brief --json"] = smbBrief

	set := func(user string, access map[string]string) error {
		_, err := h.Handle(ctx, Request{Op: OpUserFolders, User: user, Access: access})
		return err
	}
	// One mistake changes nothing.
	r.reset()
	for _, x := range []struct {
		access map[string]string
		code   string
	}{
		{map[string]string{b.ID: samba.Read, "0123456789ab": samba.Read}, CodeNotFound},
		{map[string]string{b.ID: samba.Read, a.ID: "all"}, CodeBadRequest},
	} {
		if err := set("boris", x.access); code(err) != x.code {
			t.Errorf("%v: %v", x.access, err)
		}
	}
	if err := set("nobody", map[string]string{b.ID: samba.Read}); code(err) != CodeNotFound {
		t.Errorf("nobody: %v", err)
	}
	s, err := samba.LoadSettings(h.Paths.Settings)
	must(t, err)
	if s.Folders[1].People["boris"] != "" || len(r.argvs()) != 0 {
		t.Fatalf("a refused change did something: %+v %v", s.Folders[1], r.argvs())
	}

	must(t, set("boris", map[string]string{a.ID: samba.None, b.ID: samba.Write, c.ID: ""}))
	s, err = samba.LoadSettings(h.Paths.Settings)
	must(t, err)
	if s.Folders[0].People["boris"] != samba.None || s.Folders[0].People["anna"] != samba.Write || s.Folders[1].People["boris"] != samba.Write {
		t.Errorf("%+v", s.Folders)
	}
	if _, left := s.Folders[2].People["boris"]; left {
		t.Errorf("like everybody again: %+v", s.Folders[2])
	}
	got := r.argvs()
	if n := len(slices.DeleteFunc(slices.Clone(got), func(s string) bool { return !strings.Contains(s, "reload-config") })); n != 1 {
		t.Errorf("one change, %d reloads: %v", n, got)
	}
	if !slices.Contains(got, "kill -s TERM -- 4242") || slices.ContainsFunc(got, func(s string) bool { return strings.Contains(s, "4244") || strings.Contains(s, "close-share") }) {
		t.Errorf("only the connections of boris end: %v", got)
	}
	// Nothing to change: nobody is disconnected.
	r.reset()
	must(t, set("boris", map[string]string{b.ID: samba.Write}))
	if got := r.argvs(); len(got) != 0 {
		t.Errorf("no change: %v", got)
	}
}

func TestNewPersonWithFolders(t *testing.T) {
	h, r, _ := folderHelper(t)
	f := makeFolder(t, h, samba.Folder{Name: "Secret", Pool: "tank", Everyone: samba.None})
	r.reset()
	create := func(id string) error {
		_, err := h.Handle(ctx, Request{Op: OpUserCreate, User: "dina", Password: "long enough", Actor: "anna", ActorPassword: goodPW, Access: map[string]string{id: samba.Read}})
		return err
	}
	if err := create("0123456789ab"); code(err) != CodeNotFound || len(r.argvs()) != 0 {
		t.Fatalf("an account was made for a folder that is not there: %v %v", err, r.argvs())
	}
	// useradd of the test writes the account down, as the real one does.
	h.Run = runFunc(func(stdin, name string, args ...string) (string, error) {
		if name == "useradd" {
			for p, line := range map[string]string{h.Paths.Passwd: "dina:x:1003:1003::/home/dina:/bin/bash\n"} {
				b, _ := os.ReadFile(p)
				must(t, os.WriteFile(p, append(b, line...), 0o644))
			}
			b, _ := os.ReadFile(h.Paths.Group)
			must(t, os.WriteFile(h.Paths.Group, []byte(strings.Replace(string(b), "boris", "boris,dina", 1)), 0o644))
		}
		return r.Run(ctx, stdin, name, args...)
	})
	must(t, create(f.ID))
	s, err := samba.LoadSettings(h.Paths.Settings)
	must(t, err)
	if s.Folders[0].People["dina"] != samba.Read {
		t.Errorf("%+v", s.Folders[0])
	}
}

func TestSMBClients(t *testing.T) {
	h, r, _ := newHelper(t)
	r.out["smbstatus --brief --json"] = smbBrief
	r.out["smbstatus --shares --json"] = `{"tcons":{"1":{"service":"Photos","session_id":"7","connected_at":"2027-01-01T12:00:05.5+02:00"},
"2":{"service":"IPC$","session_id":"7","connected_at":"2027-01-01T11:59:00+02:00"},"3":{"service":"Media","session_id":"9"}}}`
	resp, err := h.Handle(ctx, Request{Op: OpUserSMB, User: "boris"})
	must(t, err)
	l := resp.SMB
	if len(l) != 2 || l[0].Addr != "192.168.1.5" || l[0].Name != "" || !slices.Equal(l[0].Folders, []string{"Photos"}) ||
		l[0].Since == nil || l[0].Since.Format("15:04:05") != "09:59:00" || l[1].Addr != "fd00::5" || l[1].Name != "laptop" || l[1].Since != nil {
		t.Errorf("%+v", l)
	}
	if _, err := h.Handle(ctx, Request{Op: OpUserSMBEnd, User: "root"}); code(err) != CodeNotFound {
		t.Errorf("root: %v", err)
	}
	r.fail["smbstatus"] = true
	if resp, err = h.Handle(ctx, Request{Op: OpUserSMB, User: "boris"}); err != nil || len(resp.SMB) != 0 {
		t.Errorf("without Samba: %v %v", resp.SMB, err)
	}
}

// Warnings of a command stay out of its answer, and are in its error.
func TestExecRunnerKeepsTheAnswerClean(t *testing.T) {
	out, err := ExecRunner{}.Run(ctx, "in", "sh", "-c", `echo warning >&2; cat; echo more >&2`)
	if err != nil || out != "in" {
		t.Errorf("%q %v", out, err)
	}
	out, err = ExecRunner{}.Run(ctx, "", "sh", "-c", `echo said; echo why >&2; exit 3`)
	if err == nil || !strings.Contains(out, "said") || !strings.Contains(out, "why") || !strings.Contains(err.Error(), "why") {
		t.Errorf("%q %v", out, err)
	}
}
