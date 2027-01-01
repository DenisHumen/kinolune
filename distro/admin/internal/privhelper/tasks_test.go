// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// The job of an app is a task: with the name of the app, who asked, and
// "stopped" when a person canceled it, not "the server went down".
func TestAppJobIsATask(t *testing.T) {
	h := &Helper{AppManager: &apps.Manager{Render: apps.RenderConfig{State: t.TempDir()}}, Tasks: &tasks.Store{Dir: t.TempDir(), Live: t.TempDir(), Every: 2 * time.Millisecond}}
	record := func(phase string) {
		a := apps.App{ID: "photos", Title: "Photos"}
		a.Phase, a.Done, a.Of = phase, 1, 4
		b, _ := json.Marshal(a)
		must(t, os.WriteFile(filepath.Join(h.AppManager.Render.State, "photos.json"), b, 0o600))
	}
	last := func() tasks.Task {
		l, err := h.Tasks.List()
		must(t, err)
		if len(l) == 0 {
			t.Fatal("nothing in the history")
		}
		return l[0]
	}
	record(apps.PhaseInstalling)
	must(t, h.Tasks.Ask("app-new", "anna"))
	must(t, h.RunJob(ctx, apps.Jobs, "photos", func(context.Context) error { return nil }))
	if x := last(); x.Kind != "app_install" || x.Object != "Photos" || x.User != "anna" || x.State != tasks.OK {
		t.Errorf("%+v", x)
	}
	record(apps.PhaseUpdating)
	must(t, h.Tasks.Ask("app/photos", "max"))
	c, cancel := context.WithCancel(ctx)
	err := h.RunJob(c, apps.Jobs, "photos", func(ctx context.Context) error {
		for end := time.Now().Add(5 * time.Second); last().Progress == nil && time.Now().Before(end); time.Sleep(time.Millisecond) {
		}
		if x := last(); x.Progress == nil || *x.Progress != 0.25 {
			t.Errorf("%+v", x)
		}
		record("") // what Cancel does before it stops the unit
		cancel()
		return ctx.Err()
	})
	if x := last(); err == nil || x.Kind != "app_update" || x.User != "max" || x.State != tasks.Stopped {
		t.Errorf("%v %+v", err, x)
	}
}
