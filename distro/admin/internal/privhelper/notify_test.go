// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
)

// The password of the mailbox is never shown, and never goes to another server.
func TestNotifySettings(t *testing.T) {
	h, run, _ := newHelper(t)
	dir := t.TempDir()
	h.Paths.Notify, h.Paths.NotifySent = filepath.Join(dir, "etc", "notify.json"), filepath.Join(dir, "sent.json")
	box := func(pass string) *notify.Settings {
		return &notify.Settings{Mail: &notify.Mail{To: "a@example.com", Host: "127.0.0.1", Port: 1, User: "a@example.com", Password: pass}, Quiet: &notify.Quiet{From: "23:00", To: "08:00"}}
	}
	do := func(req Request) (string, error) {
		resp, err := h.Handle(t.Context(), req)
		b, _ := json.Marshal(resp)
		if strings.Contains(string(b), "s3cret") {
			t.Fatalf("the password is shown: %s", b)
		}
		return string(b), err
	}
	if _, err := do(Request{Op: OpNotifySet, Notify: box("")}); code(err) != CodeBadRequest || !strings.Contains(err.Error(), "mail_password") {
		t.Error(err)
	}
	if said, err := do(Request{Op: OpNotifySet, Notify: box("s3cret")}); err != nil || !strings.Contains(said, `"password":true`) {
		t.Fatal(said, err)
	}
	if fi, err := os.Stat(h.Paths.Notify); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatal(fi, err)
	}
	kept := func() *notify.Mail { s, _ := notify.LoadSettings(h.Paths.Notify); return s.Mail }
	since := kept().Since
	if _, err := do(Request{Op: OpNotifySet, Notify: box("")}); err != nil || kept().Password != "s3cret" || !kept().Since.Equal(since) || since.IsZero() {
		t.Errorf("%v %v", err, kept().Since)
	}
	for _, op := range []string{OpNotifySet, OpNotifyTest} {
		other := box("")
		other.Mail.Host = "mail.example.net"
		if _, err := do(Request{Op: op, By: notify.ByMail, Notify: other}); code(err) != CodeBadRequest {
			t.Errorf("%s: %v", op, err)
		}
	}
	// alpha-notify sends the test, as it sends the notices. It gets the
	// password, and not where others see it.
	const test = "/usr/libexec/alpha/alpha-notify test mail"
	for out, want := range map[string]string{"\n": "", "tls\nnot trusted\n": "tls"} {
		run.calls, run.out[test] = nil, out
		said, err := do(Request{Op: OpNotifyTest, By: notify.ByMail, Notify: box("")})
		if err != nil || strings.Contains(said, `"error":"`) != (want != "") || !strings.Contains(said, want) {
			t.Error(out, said, err)
		}
		if len(run.calls) != 1 || strings.Join(run.argvs(), "") != test || !strings.Contains(run.calls[0].stdin, `"password":"s3cret"`) {
			t.Errorf("%+v", run.calls)
		}
	}
	run.fail[test] = true
	if said, err := do(Request{Op: OpNotifyTest, By: notify.ByMail, Notify: box("")}); err != nil || !strings.Contains(said, `"error":"failed"`) {
		t.Error(said, err)
	}
	if _, err := do(Request{Op: OpNotifyTest, By: notify.ByNtfy, Notify: box("")}); code(err) != CodeBadRequest {
		t.Error(err)
	}
	if said, err := do(Request{Op: OpNotify}); err != nil || !strings.Contains(said, `"from":"23:00"`) {
		t.Error(said, err)
	}
}
