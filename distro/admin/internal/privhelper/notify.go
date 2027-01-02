// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"encoding/json"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// Operations on where notices go (DIST-073).
const (
	OpNotify     = "notify_get"
	OpNotifySet  = "notify_set"
	OpNotifyTest = "notify_test"
)

// NotifyOps are done by the helper with the network.
var NotifyOps = []string{OpNotify, OpNotifySet, OpNotifyTest, OpNetProbe}

// NotifyState is the settings without the password, and how it goes.
type NotifyState struct {
	Settings notify.Settings `json:"settings"`
	Password bool            `json:"password"`
	Ways     map[string]Way  `json:"ways"`
	// Error of a test.
	Error string `json:"error,omitempty"`
}

// Way out: the last notice that went, and the trouble since.
type Way struct {
	Last  time.Time `json:"last,omitzero"`
	Error string    `json:"error,omitempty"`
}

func (h *Helper) notifyOp(ctx context.Context, req Request) (resp Response, err error) {
	err = h.locked(func() error {
		have, err := notify.LoadSettings(h.Paths.Notify)
		if err != nil {
			return err
		}
		if req.Op == OpNotify {
			resp.Notify = h.notifyState(have)
			return nil
		}
		if req.Notify == nil {
			return fail(CodeBadRequest, "settings missing")
		}
		want := *req.Notify
		want.Ntfy = strings.TrimSpace(want.Ntfy)
		if m := want.Mail; m != nil {
			m.To, m.Host, m.User = strings.TrimSpace(m.To), strings.TrimSpace(m.Host), strings.TrimSpace(m.User)
			// The password kept here goes only where it went before.
			if old := have.Mail; m.Password == "" && old != nil && old.Host == m.Host && old.Port == m.Port && old.User == m.User {
				m.Password = old.Password
			}
		}
		if err := want.Check(); err != nil {
			return fail(CodeBadRequest, "%v", err)
		}
		if req.Op == OpNotifyTest {
			req.Notify = &want
			return nil // without the lock: a mail server may be slow
		}
		// What happened before somebody wanted to know is not told.
		now := h.now().UTC().Truncate(time.Second)
		if want.Ntfy != "" {
			want.NtfySince = now
			if want.Ntfy == have.Ntfy && !have.NtfySince.IsZero() {
				want.NtfySince = have.NtfySince
			}
		}
		if m := want.Mail; m != nil {
			m.Since = now
			if have.Mail != nil && have.Mail.To == m.To {
				m.Since = have.Mail.Since
			}
		}
		b, err := json.MarshalIndent(want, "", "  ")
		if err != nil {
			return err
		}
		if err := samba.WriteAtomic(h.Paths.Notify, b, 0o600); err != nil {
			return err
		}
		resp.Notify = h.notifyState(want)
		return nil
	})
	if err != nil || req.Op != OpNotifyTest && req.Op != OpNotifySet {
		return resp, err
	}
	if req.Op == OpNotifySet {
		for _, by := range []string{notify.ByMail, notify.ByNtfy} {
			if err := notify.Forget(h.Paths.NotifySent, by); err != nil {
				h.log().Warn("notices", "err", err)
			}
		}
		resp.Notify.Ways = h.notifyState(resp.Notify.Settings).Ways
		return resp, nil
	}
	if req.By == notify.ByMail && req.Notify.Mail == nil || req.By == notify.ByNtfy && req.Notify.Ntfy == "" || req.By != notify.ByMail && req.By != notify.ByNtfy {
		return resp, fail(CodeBadRequest, "by")
	}
	resp.Notify = &NotifyState{Error: h.testNotice(ctx, *req.Notify, req.By)}
	return resp, nil
}

// testNotice is sent by the program that sends the notices: another one would
// trust other servers, and a test that arrives must not promise what then does
// not come (DIST-081). It answers with a code of notify.Reason and, in the next
// line, what went wrong.
func (h *Helper) testNotice(ctx context.Context, s notify.Settings, by string) string {
	in, err := json.Marshal(s)
	if err == nil {
		var out string
		if out, err = h.Run.Run(ctx, string(in), "/usr/libexec/alpha/alpha-notify", "test", by); err == nil {
			reason, why, _ := strings.Cut(strings.TrimSpace(out), "\n")
			if reason != "" {
				h.log().Warn("test notice", "by", by, "reason", reason, "err", why)
			}
			return reason
		}
	}
	h.log().Error("test notice", "by", by, "err", err)
	return "failed"
}

func (h *Helper) notifyState(s notify.Settings) *NotifyState {
	out := &NotifyState{Settings: s, Ways: map[string]Way{}}
	if s.Mail != nil {
		m := *s.Mail
		out.Password, m.Password = m.Password != "", ""
		out.Settings.Mail = &m
	}
	for by, d := range notify.Deliveries(h.Paths.NotifySent) {
		if by == notify.ByMail && s.Mail != nil || by == notify.ByNtfy && s.Ntfy != "" {
			out.Ways[by] = Way{Last: d.Last, Error: d.Error}
		}
	}
	return out
}
