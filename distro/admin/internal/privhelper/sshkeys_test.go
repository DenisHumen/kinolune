// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"encoding/base64"
	"encoding/binary"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func sshBlob(parts ...[]byte) string {
	var b []byte
	for _, p := range parts {
		b = binary.BigEndian.AppendUint32(b, uint32(len(p)))
		b = append(b, p...)
	}
	return base64.StdEncoding.EncodeToString(b)
}

func edKey(n byte) string {
	k := make([]byte, 32)
	k[0] = n
	return "ssh-ed25519 " + sshBlob([]byte("ssh-ed25519"), k)
}

func rsaKey(bytes int) string {
	n := make([]byte, bytes+1)
	n[1], n[bytes] = 0x80, 1
	return "ssh-rsa " + sshBlob([]byte("ssh-rsa"), []byte{1, 0, 1}, n)
}

func homeOf(t *testing.T, dir, user string) string {
	home := filepath.Join(dir, "home", user)
	must(t, os.MkdirAll(home, 0o700))
	return home
}

func TestNewKey(t *testing.T) {
	for in, want := range map[string]string{
		"-----BEGIN OPENSSH PRIVATE KEY-----\nabc": "private_key",
		edKey(1) + "\n" + edKey(2):                 "one_key",
		"hello":                                    "not_a_key",
		"":                                         "not_a_key",
		"ssh-ed25519":                              "not_a_key",
		"ssh-ed25519 AAAA anna":                    "not_a_key",
		"ssh-dss " + sshBlob([]byte("ssh-dss"), []byte{1}): "not_a_key",
		"ssh-rsa " + strings.Fields(edKey(1))[1]:           "not_a_key", // another inside
		`command="rm -rf /" ` + edKey(1):                   "not_a_key",
		rsaKey(128):                                        "weak_key",
	} {
		if _, _, err := newKey(in); code(err) != CodeBadRequest || !strings.Contains(err.Error(), want) {
			t.Errorf("%.40q: %v, want %s", in, err, want)
		}
	}
	line, k, err := newKey("  " + edKey(1) + "  anna@lap\x1b[31mtop  ")
	must(t, err)
	if line != edKey(1)+" anna@lap[31mtop" || k.Comment != "anna@lap[31mtop" || !strings.HasPrefix(k.ID, "SHA256:") || len(k.ID) != 50 {
		t.Errorf("%q %+v", line, k)
	}
	if _, k, err = newKey(rsaKey(256)); err != nil || k.Bits != 2048 {
		t.Errorf("%+v %v", k, err)
	}
	k, err = parseKey(`from="10.0.0.1",command="echo \"a b\"" ` + edKey(3) + " robot")
	if err != nil || !k.Limited || k.Comment != "robot" {
		t.Errorf("%+v %v", k, err)
	}
}

func TestSSHKeys(t *testing.T) {
	h, _, dir := newHelper(t)
	home := homeOf(t, dir, "anna")
	homeOf(t, dir, "boris")
	file := filepath.Join(home, ".ssh", "keys")
	add := func(user, key, pw string) (*SSHState, error) {
		r, err := h.Handle(ctx, Request{Op: OpSSHKeyAdd, User: user, Key: key, Actor: "anna", ActorPassword: pw})
		return r.SSH, err
	}
	if _, err := add("anna", edKey(1), "wrong"); code(err) != CodeDenied {
		t.Fatalf("a wrong password: %v", err)
	}
	if _, err := os.Stat(filepath.Dir(file)); err == nil {
		t.Fatal("a refused request left something")
	}
	st, err := add("anna", edKey(1)+" laptop", goodPW)
	must(t, err)
	if len(st.Keys) != 1 || st.Keys[0].User != "anna" || st.Keys[0].Comment != "laptop" || st.AuthorizedKeys != 1 {
		t.Fatalf("%+v", st)
	}
	for p, mode := range map[string]os.FileMode{filepath.Dir(file): 0o700, file: 0o600} {
		if i, err := os.Stat(p); err != nil || i.Mode().Perm() != mode {
			t.Errorf("%s: %v %v", p, i.Mode(), err)
		}
	}
	// What stands there by hand stays as it is.
	byHand := "# mine\n" + edKey(1) + " laptop\n\nfrom=\"10.0.0.1\" " + edKey(2) + " robot\nstrange line"
	must(t, os.WriteFile(file, []byte(byHand), 0o600))
	st, err = add("anna", edKey(3), goodPW)
	must(t, err)
	if b, _ := os.ReadFile(file); string(b) != byHand+"\n"+edKey(3)+"\n" {
		t.Errorf("file = %s", b)
	}
	if len(st.Keys) != 3 || !st.Keys[1].Limited {
		t.Fatalf("%+v", st.Keys)
	}
	if _, err := add("anna", edKey(3)+" again", goodPW); code(err) != CodeConflict || !strings.Contains(err.Error(), "key_there") {
		t.Errorf("twice: %v", err)
	}
	if _, err := add("boris", edKey(4), goodPW); code(err) != CodeConflict || !strings.Contains(err.Error(), "not_admin") {
		t.Errorf("not an administrator: %v", err)
	}
	if _, err := add("nobody", edKey(4), goodPW); code(err) != CodeNotFound {
		t.Errorf("nobody: %v", err)
	}

	remove := func(user, id string) error {
		_, err := h.Handle(ctx, Request{Op: OpSSHKeyRemove, User: user, Key: id, Actor: "anna", ActorPassword: goodPW})
		return err
	}
	must(t, remove("anna", st.Keys[0].ID))
	if b, _ := os.ReadFile(file); string(b) != "# mine\n\nfrom=\"10.0.0.1\" "+edKey(2)+" robot\nstrange line\n"+edKey(3)+"\n" {
		t.Errorf("after a removal: %s", b)
	}
	if err := remove("anna", st.Keys[0].ID); code(err) != CodeNotFound {
		t.Errorf("removed twice: %v", err)
	}
	must(t, os.WriteFile(h.Paths.RootKeys, []byte(edKey(9)+" installer\n"), 0o600))
	r, err := h.Handle(ctx, Request{Op: OpSSHGet})
	must(t, err)
	if r.SSH.Keys[0].User != "root" {
		t.Fatalf("%+v", r.SSH.Keys)
	}
	must(t, remove("root", r.SSH.Keys[0].ID))
	if b, err := os.ReadFile(h.Paths.RootKeys); err != nil || len(b) != 0 {
		t.Errorf("root: %q %v", b, err)
	}
}

// A person owns their home and may put anything in the place of the file.
func TestSSHKeysOfAnUnfriendlyHome(t *testing.T) {
	secret := "ssh-ed25519 SECRET\n"
	for name, prepare := range map[string]func(t *testing.T, home, outside string){
		"the file is a link": func(t *testing.T, home, outside string) {
			must(t, os.Mkdir(filepath.Join(home, ".ssh"), 0o700))
			must(t, os.Symlink(filepath.Join(outside, "keys"), filepath.Join(home, ".ssh", "keys")))
		},
		"the directory is a link": func(t *testing.T, home, outside string) {
			must(t, os.Symlink(outside, filepath.Join(home, ".ssh")))
		},
		"the directory is a file": func(t *testing.T, home, _ string) {
			must(t, os.WriteFile(filepath.Join(home, ".ssh"), nil, 0o600))
		},
		"the file is a directory": func(t *testing.T, home, _ string) {
			must(t, os.MkdirAll(filepath.Join(home, ".ssh", "keys"), 0o700))
		},
		"the file is huge": func(t *testing.T, home, _ string) {
			must(t, os.Mkdir(filepath.Join(home, ".ssh"), 0o700))
			must(t, os.WriteFile(filepath.Join(home, ".ssh", "keys"), make([]byte, maxKeysFile+1), 0o600))
		},
	} {
		t.Run(name, func(t *testing.T) {
			h, _, dir := newHelper(t)
			outside := t.TempDir()
			must(t, os.WriteFile(filepath.Join(outside, "keys"), []byte(secret), 0o600))
			prepare(t, homeOf(t, dir, "anna"), outside)
			_, err := h.Handle(ctx, Request{Op: OpSSHKeyAdd, User: "anna", Key: edKey(1), Actor: "anna", ActorPassword: goodPW})
			if code(err) != CodeConflict || !strings.Contains(err.Error(), "strange_file") {
				t.Errorf("err = %v", err)
			}
			if b, _ := os.ReadFile(filepath.Join(outside, "keys")); string(b) != secret {
				t.Errorf("the other file is now %q", b)
			}
		})
	}
	// What a write that was cut off left behind is no hindrance.
	h, _, dir := newHelper(t)
	home := homeOf(t, dir, "anna")
	outside := filepath.Join(t.TempDir(), "x")
	must(t, os.WriteFile(outside, []byte(secret), 0o600))
	must(t, os.Mkdir(filepath.Join(home, ".ssh"), 0o700))
	must(t, os.Symlink(outside, filepath.Join(home, ".ssh", "keys.kinolune-new")))
	_, err := h.Handle(ctx, Request{Op: OpSSHKeyAdd, User: "anna", Key: edKey(1), Actor: "anna", ActorPassword: goodPW})
	must(t, err)
	if b, _ := os.ReadFile(outside); string(b) != secret {
		t.Errorf("written through a link: %q", b)
	}
}
