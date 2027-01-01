// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math/big"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"unicode"

	"golang.org/x/sys/unix"
)

// SSH keys from the web control (DIST-067). They lie where sshd looks for
// them, in the home of their person, so a key added by hand or by the
// installer is in the same list. A home belongs to its person, who may put
// anything there: everything below it is reached through os.Root, and a
// file is replaced, never written through.
const (
	OpSSHKeyAdd    = "ssh_key_add"    // User, Key: the public key; an administrator's password
	OpSSHKeyRemove = "ssh_key_remove" // User ("root" too), Key: its ID; an administrator's password
)

// SSHKey is one key that opens this computer.
type SSHKey struct {
	// ID is the fingerprint, as ssh-keygen -l writes it.
	ID      string `json:"id"`
	User    string `json:"user"`
	Type    string `json:"type"`
	Bits    int    `json:"bits,omitempty"` // RSA
	Comment string `json:"comment"`
	// Limited: with options in front, written by hand.
	Limited bool `json:"limited,omitempty"`
}

const (
	minRSA        = 2048
	maxComment    = 100
	maxKeyLine    = 16 << 10
	sshHomeLabel  = "system_u:object_r:ssh_home_t:s0"
	rootUser      = "root"
	maxKeysOfUser = 100
)

var sshKeyTypes = []string{
	"ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521",
	"sk-ssh-ed25519@openssh.com", "sk-ecdsa-sha2-nistp256@openssh.com",
}

var errNoKey = errors.New("not a public key")

// parseKey reads one line of authorized_keys.
func parseKey(line string) (SSHKey, error) {
	line = strings.TrimSpace(line)
	if line == "" || line[0] == '#' || len(line) > maxKeyLine {
		return SSHKey{}, errNoKey
	}
	var k SSHKey
	typ, rest := word(line)
	if !slices.Contains(sshKeyTypes, typ) {
		k.Limited = true
		typ, rest = word(rest)
		if !slices.Contains(sshKeyTypes, typ) {
			return SSHKey{}, errNoKey
		}
	}
	data, comment := word(rest)
	blob, err := base64.StdEncoding.DecodeString(data)
	if err != nil {
		return SSHKey{}, errNoKey
	}
	inner, more, ok := sshString(blob)
	if !ok || string(inner) != typ || len(more) == 0 {
		return SSHKey{}, errNoKey
	}
	switch typ {
	case "ssh-ed25519":
		if key, end, ok := sshString(more); !ok || len(key) != 32 || len(end) != 0 {
			return SSHKey{}, errNoKey
		}
	case "ssh-rsa":
		_, more, ok = sshString(more)
		n, end, ok2 := sshString(more)
		if !ok || !ok2 || len(end) != 0 {
			return SSHKey{}, errNoKey
		}
		k.Bits = new(big.Int).SetBytes(n).BitLen()
	}
	sum := sha256.Sum256(blob)
	k.ID = "SHA256:" + base64.RawStdEncoding.EncodeToString(sum[:])
	k.Type, k.Comment = typ, cleanComment(comment)
	return k, nil
}

// word cuts the first one off; a space inside quotes does not end it.
func word(s string) (first, rest string) {
	s = strings.TrimLeft(s, " \t")
	quoted := false
	for i := 0; i < len(s); i++ {
		switch c := s[i]; {
		case c == '\\' && i+1 < len(s) && s[i+1] == '"':
			i++
		case c == '"':
			quoted = !quoted
		case (c == ' ' || c == '\t') && !quoted:
			return s[:i], strings.TrimLeft(s[i:], " \t")
		}
	}
	return s, ""
}

func sshString(b []byte) (s, rest []byte, ok bool) {
	if len(b) < 4 {
		return nil, nil, false
	}
	n := binary.BigEndian.Uint32(b)
	if uint64(n) > uint64(len(b)-4) {
		return nil, nil, false
	}
	return b[4 : 4+n], b[4+n:], true
}

func cleanComment(s string) string {
	s = strings.Map(func(r rune) rune {
		if !unicode.IsPrint(r) {
			return -1
		}
		return r
	}, strings.ToValidUTF8(s, ""))
	if r := []rune(s); len(r) > maxComment {
		s = string(r[:maxComment])
	}
	return strings.TrimSpace(s)
}

// newKey is what a person pasted.
func newKey(s string) (line string, _ SSHKey, _ error) {
	s = strings.TrimSpace(s)
	switch {
	case strings.Contains(s, "PRIVATE KEY"):
		return "", SSHKey{}, fail(CodeBadRequest, "private_key")
	case strings.ContainsAny(s, "\r\n\x00"):
		return "", SSHKey{}, fail(CodeBadRequest, "one_key")
	}
	k, err := parseKey(s)
	if err != nil || k.Limited {
		return "", SSHKey{}, fail(CodeBadRequest, "not_a_key")
	}
	if k.Type == "ssh-rsa" && k.Bits < minRSA {
		return "", SSHKey{}, fail(CodeBadRequest, "weak_key")
	}
	_, rest := word(s)
	data, _ := word(rest)
	return strings.TrimSpace(k.Type + " " + data + " " + k.Comment), k, nil
}

// keysFile is the authorized_keys of one person.
type keysFile struct {
	user     string
	path     string
	uid, gid int
}

// keysOf finds the file: in the home of a person, which must be theirs.
func (h *Helper) keysOf(user string) (keysFile, error) {
	f := keysFile{user: user, path: strings.Replace(h.Paths.HomeGlobKeys, "*", user, 1)}
	if user == rootUser {
		f.path, f.uid = h.Paths.RootKeys, h.RootUID
		f.gid = f.uid
		return f, nil
	}
	a, _, _, err := h.human(user)
	if err != nil {
		return f, err
	}
	st, err := os.Lstat(f.home())
	if err != nil || !st.IsDir() {
		return f, fail(CodeConflict, "no_home")
	}
	sys, ok := st.Sys().(*syscall.Stat_t)
	if !ok || h.homeUID(a) != int(sys.Uid) {
		return f, fail(CodeConflict, "no_home")
	}
	f.uid, f.gid = int(sys.Uid), int(sys.Gid)
	return f, nil
}

// homeUID is the owner of a home: the person, except in tests.
func (h *Helper) homeUID(a account) int {
	if h.RootUID != 0 {
		return h.RootUID
	}
	return a.uid
}

func (f keysFile) home() string { return filepath.Dir(filepath.Dir(f.path)) }

// open gives the directory of the file; with make it is there afterwards.
func (f keysFile) open(mk bool) (*os.Root, error) {
	home, err := os.OpenRoot(f.home())
	if err != nil {
		return nil, err
	}
	defer home.Close()
	dir := filepath.Base(filepath.Dir(f.path))
	if mk {
		err := home.Mkdir(dir, 0o700)
		if err == nil {
			err = home.Lchown(dir, f.uid, f.gid)
		}
		if err != nil && !errors.Is(err, fs.ErrExist) {
			return nil, err
		}
	}
	st, err := home.Lstat(dir)
	if err != nil {
		return nil, err
	}
	if sys, ok := st.Sys().(*syscall.Stat_t); !ok || !st.IsDir() || int(sys.Uid) != f.uid {
		return nil, fail(CodeConflict, "strange_file")
	}
	d, err := home.OpenRoot(dir)
	if err == nil && mk {
		if at, e := d.Open("."); e == nil {
			label(at)
			at.Close()
		}
	}
	return d, err
}

// read gives the lines; no file is no lines.
func (f keysFile) read() ([]string, error) {
	d, err := f.open(false)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer d.Close()
	file, err := d.OpenFile(filepath.Base(f.path), os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, fail(CodeConflict, "strange_file")
	}
	defer file.Close()
	st, err := file.Stat()
	if err != nil {
		return nil, err
	}
	if sys, ok := st.Sys().(*syscall.Stat_t); !ok || !st.Mode().IsRegular() || int(sys.Uid) != f.uid || st.Size() > maxKeysFile {
		return nil, fail(CodeConflict, "strange_file")
	}
	b, err := io.ReadAll(io.LimitReader(file, maxKeysFile))
	if err != nil || len(bytes.TrimSpace(b)) == 0 {
		return nil, err
	}
	return strings.Split(strings.TrimRight(string(b), "\n"), "\n"), nil
}

// write puts a new file in the place of the old one.
func (f keysFile) write(lines []string) error {
	d, err := f.open(true)
	if err != nil {
		return err
	}
	defer d.Close()
	name := filepath.Base(f.path)
	tmp := name + ".kinolune-new"
	_ = d.Remove(tmp) // of a write that was cut off
	file, err := d.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return err
	}
	text := strings.Join(lines, "\n")
	if text != "" {
		text += "\n"
	}
	_, err = file.WriteString(text)
	if err == nil {
		err = file.Chown(f.uid, f.gid)
	}
	label(file)
	if e := file.Sync(); err == nil {
		err = e
	}
	if e := file.Close(); err == nil {
		err = e
	}
	if err == nil {
		err = d.Rename(tmp, name)
	}
	if err != nil {
		_ = d.Remove(tmp)
	}
	return err
}

// label lets sshd read it: what the helper makes in a home would have the
// label of other files there.
func label(f *os.File) {
	if _, err := os.Stat("/sys/fs/selinux/enforce"); err == nil {
		_ = unix.Fsetxattr(int(f.Fd()), "security.selinux", append([]byte(sshHomeLabel), 0), 0)
	}
}

// sshKeys lists the keys of everybody, root first.
func (h *Helper) sshKeys() []SSHKey {
	out := []SSHKey{}
	users := []string{rootUser}
	accts, _, err := h.humans()
	if err != nil {
		h.log().Warn("ssh keys", "err", err)
	}
	for _, a := range accts {
		users = append(users, a.name)
	}
	for _, u := range users {
		f, err := h.keysOf(u)
		if err != nil {
			continue
		}
		lines, err := f.read()
		if err != nil {
			h.log().Warn("ssh keys", "user", u, "err", err)
			continue
		}
		for _, l := range lines {
			if k, err := parseKey(l); err == nil && len(out) < 1000 {
				k.User = u
				out = append(out, k)
			}
		}
	}
	return out
}

func (h *Helper) addSSHKey(req Request) error {
	if err := h.verifyAdmin(req); err != nil {
		return err
	}
	line, k, err := newKey(req.Key)
	if err != nil {
		return err
	}
	_, members, _, err := h.human(req.User)
	if err != nil {
		return err
	}
	// A command line on the server is for those who run it.
	if !inAny(members, h.AdminGroups, req.User) {
		return fail(CodeConflict, "not_admin")
	}
	f, err := h.keysOf(req.User)
	if err != nil {
		return err
	}
	lines, err := f.read()
	if err != nil {
		return err
	}
	n := 0
	for _, l := range lines {
		old, err := parseKey(l)
		if err != nil {
			continue
		}
		if n++; old.ID == k.ID {
			return fail(CodeConflict, "key_there")
		}
	}
	if n >= maxKeysOfUser {
		return fail(CodeConflict, "too_many_keys")
	}
	if err := f.write(append(lines, line)); err != nil {
		return fmt.Errorf("the key was not saved: %w", err)
	}
	h.log().Info("ssh key added", "user", req.User, "key", k.ID, "actor", req.Actor)
	return nil
}

func (h *Helper) removeSSHKey(req Request) error {
	if err := h.verifyAdmin(req); err != nil {
		return err
	}
	f, err := h.keysOf(req.User)
	if err != nil {
		return err
	}
	lines, err := f.read()
	if err != nil {
		return err
	}
	left := slices.DeleteFunc(slices.Clone(lines), func(l string) bool {
		k, err := parseKey(l)
		return err == nil && k.ID == req.Key
	})
	if len(left) == len(lines) {
		return fail(CodeNotFound, "no such key")
	}
	if err := f.write(left); err != nil {
		return fmt.Errorf("the key was not removed: %w", err)
	}
	h.log().Info("ssh key removed", "user", req.User, "key", req.Key, "actor", req.Actor)
	return nil
}

func (h *Helper) sshKeyOp(ctx context.Context, req Request) (Response, error) {
	do := h.addSSHKey
	if req.Op == OpSSHKeyRemove {
		do = h.removeSSHKey
	}
	if err := h.locked(func() error { return do(req) }); err != nil {
		return Response{}, err
	}
	st, err := h.ssh(ctx)
	return Response{SSH: &st}, err
}
