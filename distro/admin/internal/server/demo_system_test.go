// SPDX-License-Identifier: MPL-2.0

package server

import (
	"cmp"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/ups"
)

// demoMachine is the system itself in the demo: its name and clock, where
// notices go, the power supply. All of it really changes until the demo ends.
type demoMachine struct {
	mu   sync.Mutex
	m    privhelper.Machine
	out  privhelper.NotifyState
	file string // settings of the power supply
}

// demoSystem is called by demoRich. ALPHA_ADMIN_DEMO_UPS is a state of
// internal/ups, or "none" without a power supply; without notices outside with
// ALPHA_ADMIN_DEMO_PLAIN.
func demoSystem(t *testing.T, e *env) {
	dir := t.TempDir()
	on := true
	d := &demoMachine{file: filepath.Join(dir, "settings.json"),
		m:   privhelper.Machine{Hostname: "kinolune", Timezone: "Europe/Kyiv", Language: "ru", NetworkTime: &on, Synced: true},
		out: privhelper.NotifyState{Ways: map[string]privhelper.Way{}}}
	e.srv.UPSDir, e.srv.UPSSettings = dir, d.file
	e.srv.Info.Hostname = func() (string, error) {
		d.mu.Lock()
		defer d.mu.Unlock()
		return d.m.Hostname, nil
	}
	if !demoPlain() {
		d.out.Settings = notify.Settings{Mail: &notify.Mail{To: "anna@example.com", Host: "smtp.example.com", Port: 465, User: "anna@example.com"},
			Off: []string{notify.AboutSpace}, Quiet: &notify.Quiet{From: "23:00", To: "08:00"}}
		d.out.Password = true
		d.out.Ways[notify.ByMail] = privhelper.Way{Last: time.Now().Add(-26 * time.Hour)}
	}
	if state := cmp.Or(os.Getenv("ALPHA_ADMIN_DEMO_UPS"), ups.Online); state != "none" {
		n := func(v int) *int { return &v }
		st := ups.Status{State: state, Model: "APC Back-UPS 700", Charge: n(100), Load: n(14), Runtime: n(41 * 60), Since: time.Now().Add(-9 * 24 * time.Hour)}
		if state != ups.Online {
			st.Charge, st.Runtime, st.Since = n(64), n(19*60), time.Now().Add(-11*time.Minute)
		}
		b, _ := json.Marshal(st)
		if err := os.WriteFile(filepath.Join(dir, "status.json"), b, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	e.srv.Accounts = demoSystemOps{e.srv.Accounts, d}
	e.srv.Backups = demoSystemOps{e.srv.Backups, d}
}

type demoSystemOps struct {
	Accounts
	d *demoMachine
}

func (o demoSystemOps) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	bad := func(err error) (privhelper.Response, error) {
		return privhelper.Response{}, fmt.Errorf("%w: %v", privhelper.ErrBadRequest, err)
	}
	if !slices.Contains([]string{privhelper.OpMachine, privhelper.OpMachineSet, privhelper.OpUPSSet, privhelper.OpNotify, privhelper.OpNotifySet, privhelper.OpNotifyTest}, req.Op) {
		return o.Accounts.Do(ctx, req)
	}
	d := o.d
	d.mu.Lock()
	defer d.mu.Unlock()
	switch req.Op {
	case privhelper.OpMachine, privhelper.OpMachineSet:
		if want := req.Machine; req.Op == privhelper.OpMachineSet {
			if err := want.Check(); err != nil {
				return bad(err)
			}
			d.m.Hostname, d.m.Timezone, d.m.Language = cmp.Or(want.Hostname, d.m.Hostname), cmp.Or(want.Timezone, d.m.Timezone), cmp.Or(want.Language, d.m.Language)
			if want.NetworkTime != nil {
				d.m.NetworkTime, d.m.Synced = want.NetworkTime, *want.NetworkTime
			}
		}
		m := d.m
		return privhelper.Response{OK: true, Machine: &m}, nil
	case privhelper.OpUPSSet:
		b, _ := json.Marshal(req.UPS)
		return privhelper.Response{OK: true}, os.WriteFile(d.file, b, 0o600)
	case privhelper.OpNotifySet, privhelper.OpNotifyTest:
		want := *req.Notify
		if m := want.Mail; m != nil {
			c, old := *m, d.out.Settings.Mail
			if c.Password == "" && d.out.Password && old != nil && old.Host == c.Host && old.Port == c.Port && old.User == c.User {
				c.Password = "kept"
			}
			want.Mail = &c
		}
		if err := want.Check(); err != nil {
			return bad(err)
		}
		if req.Op == privhelper.OpNotifyTest {
			time.Sleep(700 * time.Millisecond)
			r := o.notify()
			// A mail service that answers as real ones do.
			if m := want.Mail; req.By == notify.ByMail && m != nil {
				switch {
				case m.Password == "wrong":
					r.Notify.Error = "auth"
				case !strings.HasSuffix(m.Host, "example.com"):
					r.Notify.Error = "connect"
				}
			}
			return r, nil
		}
		if d.out.Password = want.Mail != nil; d.out.Password {
			want.Mail.Password = ""
		}
		d.out.Settings = want
		if want.Mail == nil {
			delete(d.out.Ways, notify.ByMail)
		}
	}
	return o.notify(), nil
}

func (o demoSystemOps) notify() privhelper.Response {
	n := o.d.out
	n.Error = ""
	return privhelper.Response{OK: true, Notify: &n}
}
