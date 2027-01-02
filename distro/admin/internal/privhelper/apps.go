// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"errors"
	"os"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Operations on apps (DIST-050).
const (
	OpApps         = "apps"
	OpAppInstall   = "app_install"
	OpAppAdopt     = "app_adopt"
	OpAppSet       = "app_set"
	OpAppPower     = "app_power"
	OpAppAutostart = "app_autostart"
	OpAppUpdate    = "app_update"
	OpAppUndo      = "app_undo"
	// OpAppCancel stops the fetching of images.
	OpAppCancel = "app_cancel"
	OpAppMove   = "app_move"
	// OpAppRemove: with Erase the data goes too, which needs an
	// administrator's password.
	OpAppRemove = "app_remove"
	OpAppLogs   = "app_logs"
	// OpAppSecrets shows the passwords of an app to whoever gives theirs.
	OpAppSecrets = "app_secrets"
	// OpApp is the record of one app, with its Compose text.
	OpApp = "app"
)

// AppOps are done by the apps helper: it writes units and asks systemd; the
// containers themselves are started by systemd, and the long work is a job.
var AppOps = []string{OpApps, OpAppInstall, OpAppAdopt, OpAppSet, OpAppPower, OpAppAutostart, OpAppUpdate, OpAppUndo, OpAppCancel,
	OpAppMove, OpAppRemove, OpAppLogs, OpAppSecrets, OpApp}

// AppRequest are the arguments of AppOps.
type AppRequest struct {
	ID      string    `json:"id,omitempty"`
	App     *apps.App `json:"app,omitempty"`
	Pool    string    `json:"pool,omitempty"`
	On      bool      `json:"on,omitempty"`
	Service string    `json:"service,omitempty"`
	Lines   int       `json:"lines,omitempty"`
}

// AppState is what the page shows.
type AppState struct {
	Apps []apps.View `json:"apps"`
	// Left on the pools by removed apps or another computer.
	Left []apps.Left `json:"left"`
}

// Apps is the manager of the apps.
func (h *Helper) Apps() (*apps.Manager, error) {
	_, localTime := os.Stat("/etc/localtime")
	if h.AppManager != nil {
		return h.AppManager, nil
	}
	people, err := h.groupID("alpha-users")
	if err != nil {
		return nil, err
	}
	return &apps.Manager{
		Run: h.Run,
		Render: apps.RenderConfig{
			Quadlets: "/etc/containers/systemd/kinolune", Units: h.Storage.Units, State: "/var/lib/alpha/apps",
			Pools: h.Storage.Pools, Folders: "/run/kinolune-apps", Helper: "/usr/libexec/alpha/alpha-admin-priv", PeopleID: people,
			LocalTime: localTime == nil,
		},
		Roots:    apps.FolderRoots{Media: h.Storage.Media, Pools: h.Storage.Pools},
		Lock:     "/run/alpha-admin/apps.lock",
		Registry: apps.Registry{},
		Pools: func() []string {
			var out []string
			for _, p := range storage.List(h.Storage) {
				out = append(out, p.Name)
			}
			return out
		},
		Usage:      h.usage,
		Background: h.background,
		Machine:    h.machineMark(),
		Patience:   5 * time.Minute,
		Settle:     8 * time.Second,
		Policy:     "/usr/share/alpha/containers/apps-policy.json",
		Ranges:     []string{"/etc/subuid", "/etc/subgid"},
		Log:        h.log(),
	}, nil
}

// appOp does one of the operations above.
func (h *Helper) appOp(ctx context.Context, req Request) (Response, error) {
	m, err := h.Apps()
	if err != nil {
		return Response{}, err
	}
	if req.Op == OpApps {
		return Response{Apps: &AppState{Apps: m.List(ctx), Left: m.Leftovers()}}, nil
	}
	q := req.App
	if q == nil || (req.Op == OpAppInstall || req.Op == OpAppSet) && q.App == nil {
		return Response{}, fail(CodeBadRequest, "app missing")
	}
	var a apps.App
	var resp Response
	switch req.Op {
	case OpApp:
		a, err = m.Load(q.ID)
		a = a.Hide()
	case OpAppInstall:
		a, err = m.Install(ctx, *q.App)
	case OpAppAdopt:
		a, err = m.Adopt(ctx, q.Pool, q.ID)
	case OpAppSet:
		q.App.ID = q.ID
		if req.ActorPassword != "" {
			if err := h.verifyAdmin(req); err != nil {
				return Response{}, err
			}
		}
		a, err = m.Set(ctx, *q.App, req.ActorPassword != "")
	case OpAppPower:
		a, err = m.Power(ctx, q.ID, q.On)
	case OpAppAutostart:
		a, err = m.SetAutostart(ctx, q.ID, q.On)
	case OpAppUpdate:
		a, err = m.Update(ctx, q.ID)
	case OpAppUndo:
		a, err = m.Undo(ctx, q.ID)
	case OpAppCancel:
		a, err = m.Cancel(ctx, q.ID)
	case OpAppMove:
		a, err = m.Move(ctx, q.ID, q.Pool)
	case OpAppRemove:
		return Response{}, appError(m.Remove(ctx, q.ID, req.Erase))
	case OpAppLogs:
		resp.Log, err = m.Logs(ctx, q.ID, q.Service, q.Lines)
		return resp, appError(err)
	case OpAppSecrets:
		resp.Secrets, err = m.Secrets(q.ID)
		return resp, appError(err)
	}
	var inv *apps.Invalid
	if errors.As(err, &inv) {
		return Response{Problems: inv.Problems}, nil // nothing was done
	}
	return Response{App: &a}, appError(err)
}

func appError(err error) error {
	var r *apps.Refused
	if !errors.As(err, &r) {
		return err
	}
	code := CodeConflict
	if r.Code == "not_found" || r.Code == "no_pool" {
		code = CodeNotFound
	}
	return fail(code, "%s", r.Code)
}

// appsOffFolder stops the apps that were given a folder that is replaced or
// moved; back starts them again. It waits for one that is busy.
func (h *Helper) appsOffFolder(ctx context.Context, dir string, patience time.Duration) (back func(), err error) {
	m, err := h.Apps()
	if err != nil {
		h.log().Warn("apps", "err", err)
		return func() {}, nil
	}
	for end := h.now().Add(patience); ; {
		back, err = m.OffFolder(ctx, dir)
		var r *apps.Refused
		if !errors.As(err, &r) || h.now().After(end) {
			return back, appError(err)
		}
		select {
		case <-ctx.Done():
			return back, ctx.Err()
		case <-time.After(time.Second):
		}
	}
}

// Patience with an app that is being installed or updated: a person waits for
// the answer, or hours of copying would be for nothing (BUG-929).
const (
	appPatience  = time.Minute
	movePatience = 6 * time.Hour
)

// AppsOffPool stops the apps that use a pool which goes away; back starts
// them again.
func (h *Helper) appsOffPool(ctx context.Context, pool string) (back func(), err error) {
	m, err := h.Apps()
	if err != nil {
		h.log().Warn("apps", "err", err)
		return func() {}, nil
	}
	back, err = m.OffPool(ctx, pool)
	return back, appError(err)
}
