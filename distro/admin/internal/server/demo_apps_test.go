// SPDX-License-Identifier: MPL-2.0

package server

import (
	"cmp"
	"context"
	"fmt"
	"maps"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

// demoApps plays the helper for the demo server: work takes a few seconds and
// goes through the same steps. ALPHA_ADMIN_DEMO_APPS=none begins without apps,
// =many with twenty of them.
type demoApps struct {
	mu    sync.Mutex
	list  []apps.View
	left  []apps.Left
	began map[string]time.Time
	born  time.Time
}

const demoAppWork = 12 * time.Second

var demoRoots = apps.FolderRoots{Media: "/var/srv/media", Pools: "/var/srv/pools"}

func newDemoApps() *demoApps {
	d := &demoApps{began: map[string]time.Time{}, born: time.Now(),
		left: []apps.Left{{Pool: "media", ID: "kavita", Title: "Kavita", Catalog: "kavita", Created: time.Now().AddDate(0, -2, 0)}}}
	add := func(id, state string, mem int64, change func(*apps.View)) {
		e, err := apps.Find(id)
		if err != nil {
			panic(err)
		}
		folders := map[string]string{}
		for name := range e.Folders {
			folders[name] = "/var/srv/pools/media/media/" + name
		}
		if _, ok := folders["photos"]; ok {
			folders["photos"] = "/var/srv/pools/media/photos"
		}
		c, err := e.Make(folders, 0)
		if err != nil {
			panic(err)
		}
		a := c.App.Hide()
		a.ID, a.Pool, a.Catalog, a.Autostart, a.Created, a.HasData = id, "media", id, true, time.Now().AddDate(0, -1, 0), true
		for i := range a.Services {
			a.Services[i].Digest = fmt.Sprintf("sha256:%064x", i+7)
		}
		v := apps.View{App: a, Status: apps.Status{State: state, Memory: mem, Services: map[string]apps.ServiceStatus{}}}
		for _, s := range a.Services {
			v.Status.Services[s.Name] = apps.ServiceStatus{State: state, Memory: mem / int64(len(a.Services))}
		}
		if change != nil {
			change(&v)
		}
		d.list = append(d.list, v)
	}
	if os.Getenv("ALPHA_ADMIN_DEMO_APPS") == "none" {
		d.left = nil
		return d
	}
	add("immich", "running", 2_900<<20, func(v *apps.View) { v.Newer = true; v.Services[0].Memory = 4 << 30 })
	add("nextcloud", "running", 740<<20, func(v *apps.View) {
		v.Before, v.BeforeAt = map[string]string{"app": "sha256:0"}, time.Now().Add(-20*time.Hour)
	})
	add("qbittorrent", "stopped", 0, func(v *apps.View) { v.Stopped = true })
	add("paperless", "restarting", 90<<20, func(v *apps.View) {
		v.Error, v.Detail = "start", "redis.exceptions.ConnectionError: Error 111 connecting to cache:6379. Connection refused."
	})
	if os.Getenv("ALPHA_ADMIN_DEMO_APPS") == "many" {
		for i := range 16 {
			add("uptime-kuma", "running", int64(60+i*9)<<20, func(v *apps.View) {
				v.ID, v.Title = fmt.Sprintf("watch-%d", i+1), fmt.Sprintf("Watch %d", i+1)
				v.Services[0].Ports[0].Host += i
				v.Web.Port += i
				if i == 3 {
					v.Catalog, v.Title = "", "A very long name of an app that somebody gave it once"
				}
			})
		}
	}
	return d
}

// demoShare of one core that an app takes.
func (d *demoApps) demoShare(id string) float64 {
	return map[string]float64{"immich": .11, "nextcloud": .03}[id] + .004
}

// goOn moves the work that is under way by the clock.
func (d *demoApps) goOn(now time.Time) {
	d.list = slices.DeleteFunc(d.list, func(v apps.View) bool {
		return v.Phase == apps.PhaseRemoving && now.Sub(d.began[v.ID]) > demoAppWork/2
	})
	for i := range d.list {
		v := &d.list[i]
		if v.Status.State == "running" {
			v.Status.CPU = int64(float64(now.Sub(d.born)+time.Hour) * d.demoShare(v.ID))
		}
		if v.Phase == "" {
			continue
		}
		part := float64(now.Sub(d.began[v.ID])) / float64(demoAppWork)
		switch {
		case part < .6:
			v.Step, v.Done = "fetch", int(part/.6*float64(v.Of))
		case part < 1:
			v.Step, v.HasData = "start", v.HasData || part > .75
		default:
			if v.Phase == apps.PhaseUpdating {
				v.Before, v.BeforeAt, v.Newer = map[string]string{v.Services[0].Name: "sha256:0"}, now, false
			}
			v.Pool, v.MoveTo = cmp.Or(v.MoveTo, v.Pool), ""
			v.Phase, v.Step, v.Error, v.Detail, v.Done, v.Of, v.HasData = "", "", "", "", 0, 0, true
			if v.Status.State, v.Status.Memory = "running", 210<<20; v.Stopped {
				v.Status.State, v.Status.Memory = "stopped", 0
			}
			for _, s := range v.Services {
				v.Status.Services[s.Name] = apps.ServiceStatus{State: v.Status.State, Memory: v.Status.Memory / int64(len(v.Services))}
			}
		}
	}
}

// problems: what Check says, and ports of other apps.
func (d *demoApps) problems(a apps.App) []apps.Problem {
	out := slices.DeleteFunc(a.Check(demoRoots), func(p apps.Problem) bool {
		return !p.Fatal || p.Code == "folder_read_only" || p.Code == "password_missing" || p.Where == "id"
	})
	for _, s := range a.Services {
		for j, p := range s.Ports {
			for _, o := range d.list {
				if o.ID == a.ID {
					continue
				}
				for _, os := range o.Services {
					if slices.ContainsFunc(os.Ports, func(x apps.Port) bool { return x.Host == p.Host && x.Protocol() == p.Protocol() }) {
						out = append(out, apps.Problem{Where: fmt.Sprintf("services.%s.ports.%d", s.Name, j), Code: "port_taken", Value: fmt.Sprintf("%d %s", p.Host, o.ID), Fatal: true})
					}
				}
			}
		}
	}
	return out
}

func (d *demoApps) Do(_ context.Context, req privhelper.Request) (privhelper.Response, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	now := time.Now()
	d.goOn(now)
	if req.Op == privhelper.OpApps {
		list := slices.Clone(d.list)
		for i := range list {
			list[i].Status.Services = maps.Clone(list[i].Status.Services)
		}
		return privhelper.Response{Apps: &privhelper.AppState{Apps: list, Left: slices.Clone(d.left)}}, nil
	}
	if req.ActorPassword == "wrong" {
		return privhelper.Response{}, privhelper.ErrDenied
	}
	q := req.App
	work := func(v *apps.View, phase string) {
		v.Phase, v.Step, v.Of, v.Done, d.began[v.ID] = phase, "fetch", len(v.Services), 0, now
	}
	switch req.Op {
	case privhelper.OpAppAdopt:
		e, err := apps.Find(q.ID)
		if err != nil {
			return privhelper.Response{}, privhelper.ErrNotFound
		}
		c, err := e.Make(nil, 0)
		if err != nil {
			return privhelper.Response{}, err
		}
		d.left = slices.DeleteFunc(d.left, func(l apps.Left) bool { return l.ID == q.ID })
		q.App = &c.App
		q.App.Pool, q.App.Catalog, q.App.HasData = q.Pool, q.ID, true
		q.App.LeftOut = []string{"/var/srv/pools/media/media/books"}
		q.App.Services[0].Mounts = slices.DeleteFunc(q.App.Services[0].Mounts, func(m apps.Mount) bool { return m.Folder == "" && m.Data == "" })
		fallthrough
	case privhelper.OpAppInstall:
		// A port of the catalog that is taken becomes the next free one.
		if q.App.Catalog != "" && q.App.Web != nil {
			for p := q.App.Web.Port; slices.ContainsFunc(d.problems(*q.App), func(p apps.Problem) bool { return p.Code == "port_taken" }); {
				p++
				q.App.Choose(p, 0)
			}
		}
		if p := d.problems(*q.App); len(p) > 0 && req.Op == privhelper.OpAppInstall {
			return privhelper.Response{Problems: p}, nil
		}
		v := apps.View{App: q.App.Hide(), Status: apps.Status{State: "starting", Services: map[string]apps.ServiceStatus{}}}
		v.ID, v.Autostart, v.Created = apps.MakeID(v.Title, func(id string) bool {
			return slices.ContainsFunc(d.list, func(o apps.View) bool { return o.ID == id })
		}), true, now
		work(&v, apps.PhaseInstalling)
		d.list = append(d.list, v)
		return privhelper.Response{App: &v.App}, nil
	}
	i := slices.IndexFunc(d.list, func(v apps.View) bool { return v.ID == q.ID })
	if i < 0 {
		return privhelper.Response{}, privhelper.ErrNotFound
	}
	v := &d.list[i]
	reads := req.Op == privhelper.OpAppLogs || req.Op == privhelper.OpApp || req.Op == privhelper.OpAppSecrets
	if v.Phase != "" && !reads && req.Op != privhelper.OpAppCancel {
		return privhelper.Response{}, fmt.Errorf("%w: busy", privhelper.ErrConflict)
	}
	switch req.Op {
	case privhelper.OpAppPower:
		v.Stopped, v.Status.State, v.Error, v.Detail = !q.On, map[bool]string{true: "running", false: "stopped"}[q.On], "", ""
		v.Status.Memory = map[bool]int64{true: 210 << 20}[q.On]
	case privhelper.OpAppAutostart:
		v.Autostart = q.On
	case privhelper.OpAppUpdate:
		work(v, apps.PhaseUpdating)
	case privhelper.OpAppUndo:
		v.Before = nil
		work(v, apps.PhaseUndoing)
	case privhelper.OpAppMove:
		v.MoveTo = q.Pool
		work(v, apps.PhaseMoving)
	case privhelper.OpAppCancel:
		if v.Phase == "" || v.Step != "fetch" {
			return privhelper.Response{}, fmt.Errorf("%w: no_job", privhelper.ErrConflict)
		}
		if v.HasData {
			v.Phase, v.Step = "", ""
		} else {
			v.Phase, v.Step, v.Done, v.Of, v.Error = "", "", 0, 0, apps.ErrStopped
			v.Status.State = "stopped"
		}
	case privhelper.OpAppSet:
		was := v.App
		for i := range was.Services { // the demo keeps no passwords: these stand for them
			was.Services[i].Env = slices.Clone(was.Services[i].Env)
			for j := range was.Services[i].Env {
				if e := &was.Services[i].Env[j]; e.Secret {
					e.Value = "demo-only-password"
				}
			}
		}
		if q.App.ID = v.ID; q.App.Keep(was) && req.ActorPassword == "" {
			return privhelper.Response{}, fmt.Errorf("%w: password_needed", privhelper.ErrConflict)
		}
		if p := d.problems(*q.App); len(p) > 0 {
			return privhelper.Response{Problems: p}, nil
		}
		q.App.Catalog, q.App.Pool, q.App.Created, q.App.Autostart, q.App.State, q.App.HasData = v.Catalog, v.Pool, v.Created, v.Autostart, v.State, true
		v.App, v.LeftOut = q.App.Hide(), nil
		work(v, apps.PhaseInstalling)
	case privhelper.OpAppRemove:
		if !req.Erase {
			d.left = append(d.left, apps.Left{Pool: v.Pool, ID: v.ID, Title: v.Title, Catalog: v.Catalog, Created: v.Created, Here: true})
		}
		work(v, apps.PhaseRemoving)
		return privhelper.Response{}, nil
	case privhelper.OpApp: // as it is
	case privhelper.OpAppSecrets:
		out := map[string]string{}
		for _, s := range v.Services {
			for _, e := range s.Env {
				if e.Secret {
					out[s.Name+"/"+e.Name] = "demo-only-password"
				}
			}
		}
		return privhelper.Response{Secrets: out}, nil
	case privhelper.OpAppLogs:
		return privhelper.Response{Log: d.log(*v, q.Service, now)}, nil
	}
	return privhelper.Response{App: &v.App}, nil
}

func (d *demoApps) log(v apps.View, service string, now time.Time) []apps.Line {
	var l []apps.Line
	put := func(ago int, s, text string) {
		if service == "" || service == s {
			l = append(l, apps.Line{At: now.Add(-time.Duration(ago) * time.Second).Truncate(time.Second), Service: s, Text: text})
		}
	}
	first := v.Services[0].Name
	for n := range 24 {
		s := v.Services[n%len(v.Services)].Name
		put(1800-n*61, s, fmt.Sprintf("GET /api/health 200, %d ms", 8+n*7%13))
	}
	if v.Error != "" {
		for range 2 {
			put(40, first, "Starting "+strings.ToLower(v.Title))
			put(36, first, "WARNING: cache is not ready, trying again")
			put(31, first, v.Detail)
		}
		put(30, first, "Exited with code 1")
	}
	return l
}
