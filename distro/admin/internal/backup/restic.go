// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"bufio"
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"encoding/base32"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"
)

// Restic runs restic: env on top of a bare environment, stdout to out (nil:
// dropped). A failure is a *ResticError.
type Restic func(ctx context.Context, env []string, out io.Writer, args ...string) error

// Codes of failures, worded by the admin page.
const (
	FailFull     = "full"     // no space in the target
	FailAuth     = "auth"     // access refused
	FailNetwork  = "network"  // no connection
	FailDisk     = "disk"     // the disk is not connected
	FailKey      = "key"      // the repository has another key
	FailMissing  = "missing"  // no repository in this place
	FailPartial  = "partial"  // some files could not be read
	FailStopped  = "stopped"  // the job was cut off
	FailCanceled = "canceled" // the owner stopped the job
	FailDamaged  = "damaged"  // the check found errors
	FailMismatch = "mismatch" // restored files differ
	FailHostKey  = "host_key" // another machine answers there
	FailNoShell  = "no_shell" // our key has to be added by hand
	FailOther    = "other"
)

// ResticError is a failed run of restic, or of the Program of OpenSSH.
type ResticError struct {
	Program string
	Exit    int
	Text    string
}

func (e *ResticError) Error() string {
	return fmt.Sprintf("%s: %s (exit %d)", cmp.Or(e.Program, "restic"), e.Text, e.Exit)
}

// failure with a code of its own.
type failure struct {
	code string
	err  error
}

func (f *failure) Error() string { return f.err.Error() }
func (f *failure) Unwrap() error { return f.err }

func failed(code, format string, a ...any) error { return &failure{code, fmt.Errorf(format, a...)} }

// ErrorCode sorts a failure into one of the codes.
func ErrorCode(err error) string {
	var f *failure
	if errors.As(err, &f) {
		return f.code
	}
	var r *ResticError
	if !errors.As(err, &r) {
		if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
			return FailStopped
		}
		return FailOther
	}
	exit := r.Exit
	if r.Program != "" {
		exit = 0 // means something else there
	}
	switch exit {
	case 3:
		return FailPartial
	case 10:
		return FailMissing
	case 12:
		return FailKey
	case 130:
		return FailStopped
	}
	s := strings.ToLower(r.Text)
	has := func(xs ...string) bool {
		for _, x := range xs {
			if strings.Contains(s, x) {
				return true
			}
		}
		return false
	}
	switch {
	case has("host key verification failed", "remote host identification has changed", "no matching host key type"):
		return FailHostKey
	case has("no space left", "disk quota exceeded", "storage cap", "quota"):
		return FailFull
	case has("access denied", "accessdenied", "forbidden", "invalidaccesskeyid", "signaturedoesnotmatch", "access key", "unauthorized", "permission denied (", "permission denied, please", "too many authentication failures"):
		return FailAuth
	case has("no such host", "connection refused", "network is unreachable", "no route to host", "i/o timeout", "tls:", "x509", "connection reset", "deadline exceeded", "could not resolve hostname",
		"connection timed out", "connection closed", "closed by remote host", "broken pipe", "connection lost", "unable to start the sftp session"):
		return FailNetwork
	// Only what restic itself says about the content of the repository: a
	// disk that went away or a name it cannot find is no damage.
	case has("repository contains errors", "ciphertext verification failed", "damaged", "unexpected pack id", "does not match id", "invalid data returned", "hash mismatch"):
		return FailDamaged
	}
	return FailOther
}

// tail keeps the end of what is written to it.
type tail struct{ b []byte }

func (t *tail) Write(p []byte) (int, error) {
	t.b = append(t.b, p...)
	if len(t.b) > 8<<10 {
		t.b = t.b[len(t.b)-(8<<10):]
	}
	return len(p), nil
}

// text of an error: restic prints errors of --json as JSON lines.
func (t *tail) text() string {
	var out []string
	for _, l := range strings.Split(string(t.b), "\n") {
		l = strings.TrimSpace(l)
		var j struct {
			Message string `json:"message"`
			Error   struct {
				Message string `json:"message"`
			} `json:"error"`
		}
		if strings.HasPrefix(l, "{") && json.Unmarshal([]byte(l), &j) == nil {
			l = j.Message + j.Error.Message
		}
		if l != "" {
			out = append(out, l)
		}
	}
	if len(out) > 3 {
		out = out[len(out)-3:]
	}
	s := strings.Join(out, "; ")
	if r := []rune(s); len(r) > 400 {
		s = "…" + string(r[len(r)-400:])
	}
	return s
}

// ExecRestic runs the real restic.
func ExecRestic(ctx context.Context, env []string, out io.Writer, args ...string) error {
	env, ssh := sftpArgs(env)
	cmd := exec.CommandContext(ctx, "restic", append(ssh, args...)...)
	cmd.Env = append([]string{"PATH=/usr/sbin:/usr/bin", "LANG=C.UTF-8"}, env...)
	// SIGINT first: restic removes its lock.
	cmd.Cancel = func() error { return cmd.Process.Signal(os.Interrupt) }
	cmd.WaitDelay = 20 * time.Second
	var errText tail
	cmd.Stdout, cmd.Stderr = out, &errText
	err := cmd.Run()
	if err == nil {
		return nil
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		return &ResticError{Exit: ee.ExitCode(), Text: errText.text()}
	}
	return err
}

// env of restic for t. Secrets go through files and the environment, never
// through the command line, which every user can read.
func (m *Manager) env(ctx context.Context, t Target, sec Secret, passwordFile string) ([]string, error) {
	cache := filepath.Join(m.Cache, t.ID)
	if err := os.MkdirAll(cache, 0o700); err != nil {
		return nil, err
	}
	env := []string{
		"RESTIC_REPOSITORY=" + m.repository(t),
		"RESTIC_PASSWORD_FILE=" + passwordFile,
		"RESTIC_CACHE_DIR=" + cache,
		// Packs are built here: /tmp is memory.
		"TMPDIR=" + cache,
		"RESTIC_PROGRESS_FPS=1",
	}
	if m.feature(ctx) {
		env = append(env, "RESTIC_FEATURES="+hardlinkFeature)
	}
	if t.Kind == KindS3 {
		env = append(env, "AWS_ACCESS_KEY_ID="+sec.AccessKey, "AWS_SECRET_ACCESS_KEY="+sec.SecretKey)
		if t.Region != "" {
			env = append(env, "AWS_DEFAULT_REGION="+t.Region)
		}
	}
	if t.Kind == KindSFTP {
		opts, err := m.sshOptions(t)
		if err != nil {
			return nil, err
		}
		env = append(env, sftpArgsEnv+"="+strings.Join(append(opts, "-o", "BatchMode=yes"), " "))
	}
	return env, nil
}

// hardlinkFeature: every btrfs snapshot has a device number of its own, and
// without this flag restic describes every folder anew each time (7.2 MB
// instead of 0.24 for one changed file in 20 thousand).
const hardlinkFeature = "device-id-for-hardlinks"

// feature: this restic knows the flag. It is experimental, and restic stops
// at a flag it does not know.
func (m *Manager) feature(ctx context.Context) bool {
	var out bytes.Buffer
	return m.Restic(ctx, nil, &out, "features") == nil && strings.Contains(out.String(), hardlinkFeature)
}

func (m *Manager) repository(t Target) string {
	if t.Kind == KindS3 {
		return "s3:" + strings.TrimSuffix(t.Endpoint, "/") + "/" + t.Bucket + "/" + t.Prefix
	}
	if t.Kind == KindSFTP {
		// One slash: from the home folder; two: from the root.
		return "sftp://" + t.User + "@" + net.JoinHostPort(t.Host, t.port()) + "/" + t.Path
	}
	return filepath.Join(m.mountPoint(t.ID), Folder, t.Folder)
}

// lines calls f with every JSON line written to it.
type lines struct {
	f   func([]byte)
	buf []byte
}

func (l *lines) Write(p []byte) (int, error) {
	l.buf = append(l.buf, p...)
	for {
		i := bytes.IndexByte(l.buf, '\n')
		if i < 0 {
			break
		}
		if b := bytes.TrimSpace(l.buf[:i]); len(b) > 0 && b[0] == '{' {
			l.f(b)
		}
		l.buf = l.buf[i+1:]
	}
	if len(l.buf) > 1<<20 {
		l.buf = nil
	}
	return len(p), nil
}

// --- keys ------------------------------------------------------------------------------

const groupLen = 4

// newRecoveryKey is 140 random bits as seven groups of four: letters and
// 2–7, nothing that is easy to misread twice.
func newRecoveryKey() string {
	var b [18]byte
	_, _ = rand.Read(b[:])
	s := base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(b[:])[:28]
	var g []string
	for i := 0; i < len(s); i += groupLen {
		g = append(g, s[i:i+groupLen])
	}
	return strings.Join(g, "-")
}

// NormalizeKey reads a typed recovery key: any case, any separators, and
// the digits that are not in its alphabet as the letters they look like.
func NormalizeKey(s string) (string, error) {
	s = strings.NewReplacer("0", "O", "1", "I", "8", "B").Replace(strings.ToUpper(s))
	var b strings.Builder
	n := 0
	for _, r := range s {
		switch {
		case r >= 'A' && r <= 'Z' || r >= '2' && r <= '7':
			if n > 0 && n%groupLen == 0 {
				b.WriteByte('-')
			}
			b.WriteRune(r)
			n++
		case r == '-' || r == ' ' || r == '\t' || r == '\n' || r == '\r':
		default:
			return "", invalid("the recovery key has only letters and digits")
		}
	}
	if n != 28 {
		return "", invalid("the recovery key has 28 characters, not %d", n)
	}
	return b.String(), nil
}

func newID() string {
	var b [5]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

func newMachineKey() []byte {
	var b [32]byte
	_, _ = rand.Read(b[:])
	return []byte(hex.EncodeToString(b[:]) + "\n")
}

// withFile gives f a root-only file with text in memory (/run).
func (m *Manager) withFile(text string, f func(path string) error) error {
	if err := os.MkdirAll(m.RunDir, 0o700); err != nil {
		return err
	}
	t, err := os.CreateTemp(m.RunDir, "key-")
	if err != nil {
		return err
	}
	defer os.Remove(t.Name())
	if _, err := io.WriteString(t, text+"\n"); err != nil {
		t.Close()
		return err
	}
	if err := t.Close(); err != nil {
		return err
	}
	return f(t.Name())
}

type resticKey struct {
	Current bool   `json:"current"`
	ID      string `json:"id"`
}

func (m *Manager) keys(ctx context.Context, env []string) ([]resticKey, error) {
	var out bytes.Buffer
	if err := m.Restic(ctx, env, &out, "key", "list", "--json"); err != nil {
		return nil, err
	}
	var ks []resticKey
	return ks, json.Unmarshal(out.Bytes(), &ks)
}

// addKey adds password as one more key and returns its id.
func (m *Manager) addKey(ctx context.Context, env []string, password string) (string, error) {
	old, err := m.keys(ctx, env)
	if err != nil {
		return "", err
	}
	if err := m.withFile(password, func(p string) error {
		return m.Restic(ctx, env, nil, "key", "add", "--new-password-file", p)
	}); err != nil {
		return "", err
	}
	now, err := m.keys(ctx, env)
	if err != nil {
		return "", err
	}
	for _, k := range now {
		known := false
		for _, o := range old {
			known = known || o.ID == k.ID
		}
		if !known {
			return k.ID, nil
		}
	}
	return "", errors.New("restic did not add the key")
}

// --- copies ----------------------------------------------------------------------------

func (m *Manager) copies(ctx context.Context, env []string) ([]Copy, error) {
	var out bytes.Buffer
	if err := m.Restic(ctx, env, &out, "snapshots", "--json"); err != nil {
		return nil, err
	}
	var raw []struct {
		ID       string    `json:"id"`
		Time     time.Time `json:"time"`
		Hostname string    `json:"hostname"`
		Paths    []string  `json:"paths"`
		Summary  struct {
			Files int64 `json:"total_files_processed"`
			Bytes int64 `json:"total_bytes_processed"`
		} `json:"summary"`
	}
	if err := json.Unmarshal(out.Bytes(), &raw); err != nil {
		return nil, err
	}
	cs := []Copy{}
	for i := len(raw) - 1; i >= 0; i-- {
		r := raw[i]
		c := Copy{ID: r.ID, Time: r.Time.UTC().Truncate(time.Second), Host: r.Hostname, Files: r.Summary.Files, Bytes: r.Summary.Bytes, Sources: []string{}}
		for _, p := range r.Paths {
			if s, ok := strings.CutPrefix(p, sourceRoot+"/"); ok && s != systemSource && checkSource(s) == nil {
				c.Sources = append(c.Sources, s)
			}
		}
		cs = append(cs, c)
	}
	return cs, nil
}

// pick n files of a copy at random (reservoir), skipping huge ones and those
// whose names are not UTF-8: restic lists such a name with U+FFFD in it and
// then cannot find it (it copies and restores the file all the same).
func (m *Manager) pick(ctx context.Context, env []string, id string, n int) ([]string, error) {
	pr, pw := io.Pipe()
	done := make(chan error, 1)
	go func() {
		err := m.Restic(ctx, env, pw, "ls", "--json", id)
		pw.CloseWithError(err)
		done <- err
	}()
	var got []string
	seen, skipped := 0, 0
	sc := bufio.NewScanner(pr)
	sc.Buffer(make([]byte, 64<<10), 4<<20)
	for sc.Scan() {
		var e struct {
			Type string `json:"type"`
			Path string `json:"path"`
			Size int64  `json:"size"`
		}
		if json.Unmarshal(sc.Bytes(), &e) != nil || e.Type != "file" || e.Size > 256<<20 || strings.HasPrefix(e.Path, filepath.Join(sourceRoot, systemSource)) {
			continue
		}
		if strings.ContainsRune(e.Path, utf8.RuneError) {
			skipped++
			continue
		}
		seen++
		if len(got) < n {
			got = append(got, e.Path)
		} else if i := randInt(seen); i < n {
			got[i] = e.Path
		}
	}
	pr.CloseWithError(io.ErrClosedPipe)
	if err := <-done; err != nil && sc.Err() == nil {
		return nil, err
	}
	if skipped > 0 {
		m.log().Info("names that are not UTF-8 are left out of the trial", "files", skipped)
	}
	return got, sc.Err()
}
