// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// Another NAS: any machine with SFTP. restic talks to it through OpenSSH.
// The NAS signs in with a key of its own; a password is used at most once, to
// put that key there. The other machine's key is shown to the owner first and
// is the only one accepted from then on.

// WarnCanDeleteAll: whoever takes over this NAS can delete the copies too.
const WarnCanDeleteAll = "can_delete_copies"

// askpass prints the file named in askpassEnv (OpenSSH asks it for the password).
const (
	askpassEnv     = "KINOLUNE_ASKPASS_FILE"
	defaultAskpass = "/usr/libexec/alpha/alpha-ssh-askpass"
	// sftpArgsEnv carries the ssh options to ExecRestic: restic has no
	// variable for them.
	sftpArgsEnv = "KINOLUNE_SFTP_ARGS"
	// hostAlias stands for the other machine in its known_hosts file.
	hostAlias = "kinolune-backup"
)

var (
	hostRE    = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9._-]{0,251}[A-Za-z0-9])?$`)
	userRE    = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_.@-]{0,63}$`)
	hostKeyRE = regexp.MustCompile(`^(ssh-ed25519|ecdsa-sha2-nistp(?:256|384|521)|ssh-rsa) ([A-Za-z0-9+/]{40,}={0,2})$`)
)

// SSH runs one of the OpenSSH programs and returns its output.
type SSH func(ctx context.Context, env []string, stdin, name string, args ...string) (string, error)

// ExecSSH runs the real one.
func ExecSSH(ctx context.Context, env []string, stdin, name string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = append([]string{"PATH=/usr/sbin:/usr/bin", "LANG=C.UTF-8"}, env...)
	cmd.WaitDelay = 5 * time.Second
	var out bytes.Buffer
	var errText tail
	cmd.Stdin, cmd.Stdout, cmd.Stderr = strings.NewReader(stdin), &out, &errText
	err := cmd.Run()
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		return out.String(), &ResticError{Program: name, Exit: ee.ExitCode(), Text: errText.text()}
	}
	return out.String(), err
}

// OtherHost is what the owner has to see before trusting another machine.
type OtherHost struct {
	// HostKey goes back in the Spec; Fingerprint is what that machine shows.
	HostKey     string `json:"host_key"`
	Fingerprint string `json:"fingerprint"`
	// PublicKey of this NAS, for the list of allowed keys over there.
	PublicKey string `json:"public_key"`
}

func validHost(h string) bool { return hostRE.MatchString(h) || net.ParseIP(h) != nil }

// checkSFTP: the fields of another NAS.
func (s Spec) checkSFTP() error {
	switch {
	case !validHost(s.Host):
		return invalid("bad address")
	case s.Port < 0 || s.Port > 65535:
		return invalid("bad port")
	case !userRE.MatchString(s.User):
		return invalid("bad user name")
	case !prefixRE.MatchString(strings.TrimPrefix(s.Path, "/")) || len(s.Path) > 200:
		return invalid("bad folder on the other NAS")
	}
	_, err := fingerprint(s.HostKey)
	return err
}

func (s Spec) port() string {
	if s.Port == 0 {
		return "22"
	}
	return strconv.Itoa(s.Port)
}

// fingerprint of "type base64", the way ssh and other systems show it.
func fingerprint(key string) (string, error) {
	x := hostKeyRE.FindStringSubmatch(key)
	if x == nil || len(key) > 4096 {
		return "", invalid("bad key of the other NAS")
	}
	blob, err := base64.StdEncoding.DecodeString(x[2])
	// The key says its type itself: they have to agree.
	if err != nil || len(blob) < 4 || int(binary.BigEndian.Uint32(blob)) != len(x[1]) || !bytes.HasPrefix(blob[4:], []byte(x[1])) {
		return "", invalid("bad key of the other NAS")
	}
	sum := sha256.Sum256(blob)
	return "SHA256:" + base64.RawStdEncoding.EncodeToString(sum[:]), nil
}

func (m *Manager) keyFile() string { return m.file("ssh", "id_ed25519") }

// publicKey of this NAS; the key is made when it is first needed.
func (m *Manager) publicKey(ctx context.Context) (string, error) {
	var key string
	err := m.flock(ctx, "ssh-key", time.Minute, func() error {
		b, err := os.ReadFile(m.keyFile() + ".pub")
		if errors.Is(err, os.ErrNotExist) {
			if err := os.MkdirAll(filepath.Dir(m.keyFile()), 0o700); err != nil {
				return err
			}
			// Half of a pair is of no use, and ssh-keygen would ask about it.
			_ = os.Remove(m.keyFile())
			if _, err := m.SSH(ctx, nil, "", "ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "kinolune-backup", "-f", m.keyFile()); err != nil {
				return err
			}
			b, err = os.ReadFile(m.keyFile() + ".pub")
		}
		key = strings.TrimSpace(string(b))
		return err
	})
	return key, err
}

// LookAt another machine: its key, and ours to put there. Nothing is trusted yet.
func (m *Manager) LookAt(ctx context.Context, host string, port int) (OtherHost, error) {
	s := Spec{Host: host, Port: port}
	if !validHost(host) || port < 0 || port > 65535 {
		return OtherHost{}, invalid("bad address")
	}
	out, err := m.SSH(ctx, nil, "", "ssh-keyscan", "-T", "10", "-p", s.port(), "-t", "ed25519,ecdsa,rsa", host)
	h := OtherHost{HostKey: pickHostKey(out)}
	if h.HostKey == "" {
		if err != nil && ctx.Err() != nil {
			return h, err
		}
		return h, failed(FailNetwork, "%s does not answer over SSH on port %s", host, s.port())
	}
	if h.Fingerprint, err = fingerprint(h.HostKey); err != nil {
		return h, err
	}
	h.PublicKey, err = m.publicKey(ctx)
	return h, err
}

// pickHostKey from the lines of ssh-keyscan ("host type key"), the best type first.
func pickHostKey(scan string) string {
	best, rank := "", len(scan)
	for _, l := range strings.Split(scan, "\n") {
		_, key, ok := strings.Cut(strings.TrimSpace(l), " ")
		if !ok || strings.HasPrefix(l, "#") || !hostKeyRE.MatchString(key) {
			continue
		}
		r := 2
		switch {
		case strings.HasPrefix(key, "ssh-ed25519"):
			r = 0
		case strings.HasPrefix(key, "ecdsa"):
			r = 1
		}
		if best == "" || r < rank {
			best, rank = key, r
		}
	}
	return best
}

// sshOptions for t: only its own machine key and our own key.
func (m *Manager) sshOptions(t Target) ([]string, error) {
	known := m.file("ssh", "known-"+t.ID)
	if err := os.MkdirAll(filepath.Dir(known), 0o700); err != nil {
		return nil, err
	}
	if err := samba.WriteAtomic(known, []byte(hostAlias+" "+t.HostKey+"\n"), 0o600); err != nil {
		return nil, err
	}
	out := []string{"-F", "none", "-i", m.keyFile()}
	for _, o := range []string{
		"IdentitiesOnly=yes", "UserKnownHostsFile=" + known, "GlobalKnownHostsFile=/dev/null", "HostKeyAlias=" + hostAlias,
		"StrictHostKeyChecking=yes", "UpdateHostKeys=no", "ConnectTimeout=15", "ServerAliveInterval=15", "ServerAliveCountMax=4",
	} {
		out = append(out, "-o", o)
	}
	return out, nil
}

// sftp runs commands on the other machine and returns what it printed.
func (m *Manager) sftp(ctx context.Context, t Target, commands string) (string, error) {
	opts, err := m.sshOptions(t)
	if err != nil {
		return "", err
	}
	host := t.Host
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	return m.SSH(ctx, nil, commands+"\n", "sftp", append(opts, "-b", "-", "-P", t.port(), t.User+"@"+host)...)
}

// sftpReach: that machine answers with its own key and lets us in.
func (m *Manager) sftpReach(ctx context.Context, t Target) error {
	var err error
	for _, wait := range []time.Duration{0, 5 * time.Second, 15 * time.Second} {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(wait):
		}
		if _, err = m.sftp(ctx, t, "pwd"); err == nil {
			return nil
		}
		// Only a bad connection may be better in a moment.
		if ErrorCode(err) != FailNetwork {
			break
		}
	}
	return err
}

// sftpEnter before the repository is made or opened: with a password, our key
// is put there first. The password is not kept.
func (m *Manager) sftpEnter(ctx context.Context, t Target, sec Secret) ([]string, error) {
	pub, err := m.publicKey(ctx)
	if err != nil {
		return nil, err
	}
	if sec.Password != "" {
		if err := m.authorize(ctx, t, sec.Password, pub); err != nil {
			return nil, err
		}
	}
	return []string{WarnCanDeleteAll}, m.sftpReach(ctx, t)
}

// authorize adds our key to the allowed ones of that user, for files only:
// "restrict" gives no terminal and no forwarding.
func (m *Manager) authorize(ctx context.Context, t Target, password, pub string) error {
	opts, err := m.sshOptions(t)
	if err != nil {
		return err
	}
	// The key comes on standard input; a file that does not end with a new
	// line must not swallow it.
	const script = `umask 077; mkdir -p .ssh && cd .ssh && k=$(cat) && touch authorized_keys && ` +
		`{ grep -qF "$k" authorized_keys || { [ -z "$(tail -c1 authorized_keys)" ] || echo; echo "restrict $k"; } >>authorized_keys; }`
	return m.withFile(password, func(file string) error {
		env := []string{"SSH_ASKPASS=" + m.Askpass, "SSH_ASKPASS_REQUIRE=force", askpassEnv + "=" + file}
		_, err := m.SSH(ctx, env, pub+"\n", "ssh", append(opts, "-o", "PubkeyAuthentication=no",
			"-o", "PreferredAuthentications=password,keyboard-interactive", "-o", "NumberOfPasswordPrompts=1",
			"-T", "-p", t.port(), "-l", t.User, "--", t.Host, script)...)
		if err != nil && ErrorCode(err) == FailOther {
			// Signed in, but there is no shell or no home folder.
			return failed(FailNoShell, "the key could not be added: %w", err)
		}
		return err
	})
}

// sftpArgs takes the ssh options for restic out of env.
func sftpArgs(env []string) (rest, args []string) {
	for _, e := range env {
		if v, ok := strings.CutPrefix(e, sftpArgsEnv+"="); ok {
			args = []string{"-o", "sftp.args=" + v}
			continue
		}
		rest = append(rest, e)
	}
	return rest, args
}
