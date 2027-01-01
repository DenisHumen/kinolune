// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"fmt"
	"os"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

// Log-ins, SSH keys and the check of the network in the demo (DIST-067,
// DIST-071). The password of every Wi-Fi network is fakebus.WifiPassword.
// ALPHA_ADMIN_DEMO_CABLE=0 takes the cable out: a new Wi-Fi waits for a
// person then.

// demoInternet answers the one question of the network check.
type demoInternet struct{ Accounts }

func (d demoInternet) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	if req.Op != privhelper.OpNetProbe {
		return d.Accounts.Do(ctx, req)
	}
	time.Sleep(600 * time.Millisecond) // a real check is not over at once
	return privhelper.Response{OK: true, NetProbe: &privhelper.NetProbe{OK: true, MS: 14}}, nil
}

// demoKeys refuses what the real helper refuses.
type demoKeys struct {
	Accounts
	f *fakeAccounts
}

func (d demoKeys) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	if req.Op != privhelper.OpSSHKeyAdd && req.Op != privhelper.OpSSHKeyRemove {
		return d.Accounts.Do(ctx, req)
	}
	time.Sleep(300 * time.Millisecond)
	if req.ActorPassword != "correct horse" {
		return privhelper.Response{}, privhelper.ErrDenied
	}
	d.f.mu.Lock()
	defer d.f.mu.Unlock()
	keys := slices.Clone(d.f.ssh.Keys)
	if req.Op == privhelper.OpSSHKeyRemove {
		keys = slices.DeleteFunc(keys, func(k privhelper.SSHKey) bool { return k.ID == req.Key && k.User == req.User })
	} else {
		w := strings.Fields(req.Key)
		blob := []byte{}
		if len(w) > 1 {
			blob, _ = base64.StdEncoding.DecodeString(w[1])
		}
		if len(blob) < 40 || w[0] != "ssh-ed25519" && w[0] != "ssh-rsa" {
			return privhelper.Response{}, fmt.Errorf("%w: not_a_key", privhelper.ErrBadRequest)
		}
		sum := sha256.Sum256(blob)
		k := privhelper.SSHKey{ID: "SHA256:" + base64.RawStdEncoding.EncodeToString(sum[:]), User: req.User, Type: w[0], Comment: strings.Join(w[2:], " ")}
		if k.Type == "ssh-rsa" {
			k.Bits = 4096
		}
		if slices.ContainsFunc(keys, func(o privhelper.SSHKey) bool { return o.ID == k.ID && o.User == k.User }) {
			return privhelper.Response{}, fmt.Errorf("%w: key_there", privhelper.ErrConflict)
		}
		keys = append(keys, k)
	}
	d.f.ssh.Keys, d.f.ssh.AuthorizedKeys = keys, len(keys)
	s := d.f.ssh
	return privhelper.Response{OK: true, SSH: &s}, nil
}

// demoAccess goes last: it stands before the other helpers of the demo.
func demoAccess(e *env, first Accounts) {
	f, ok := first.(*fakeAccounts)
	if !ok {
		return
	}
	e.srv.Backups = demoInternet{e.srv.Backups}
	e.srv.Accounts = demoKeys{e.srv.Accounts, f}
	f.ssh.Keys = append(f.ssh.Keys, privhelper.SSHKey{ID: "SHA256:k3Jx0bVq7Yw2Lm9PzR5sTnA8cHdE1fGuI6oKyXvWZ4M", User: "anna", Type: "ssh-rsa", Bits: 3072, Comment: "backup of the old server in the cellar, do not remove before summer", Limited: true})
	f.ssh.AuthorizedKeys = len(f.ssh.Keys)

	const phone = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1"
	const linux = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"
	e.srv.Sessions.Create("anna", 1000, auth.RoleAdmin, "192.168.1.77", "", phone)
	e.srv.Sessions.Create("anna", 1000, auth.RoleAdmin, "local:uid=1000", "", "")
	ago := func(d time.Duration) time.Time { return time.Now().Add(-d) }
	for _, n := range []auth.Login{
		{Time: ago(150 * time.Minute), Addr: "192.168.1.143", Agent: linux, Failed: 1},
		{Time: ago(100 * time.Minute), User: "anna", Addr: "local:uid=1000"},
		{Time: ago(80 * time.Minute), User: "boris", Addr: "fe80::aede:48ff:fe00:1122", Agent: linux},
		{Time: ago(70 * time.Minute), User: "boris", Addr: "192.168.1.20", Agent: "curl/8.11.0"},
		{Time: ago(50 * time.Minute), User: "anna", Addr: "192.168.1.14", Agent: linux},
		{Time: ago(30 * time.Minute), User: "boris", Addr: "192.168.1.20", Agent: linux, Failed: 2},
		{Time: ago(9 * time.Minute), User: "anna", Addr: "192.168.1.77", Agent: phone},
	} {
		_ = e.srv.Logins.Add(n)
	}
	if os.Getenv("ALPHA_ADMIN_DEMO_CABLE") == "0" {
		e.bus.UnplugCable()
		_ = e.bus.UseWifi()
	}
}
