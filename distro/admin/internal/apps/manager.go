// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
)

// Runner runs a system command without a shell (privhelper.Runner).
type Runner interface {
	Run(ctx context.Context, stdin string, name string, args ...string) (string, error)
}

// Manager keeps the apps: their records, units, data and jobs. It runs as
// root; requests change the record and start a job, the job does the work and
// can be cut off anywhere.
type Manager struct {
	Run    Runner
	Render RenderConfig
	Roots  FolderRoots
	// Lock serialises changes of the records (flock).
	Lock     string
	Registry interface {
		Digest(ctx context.Context, image string) (string, error)
	}
	// Pools that are there now, by name.
	Pools func() []string
	// Usage of a file system and whether something is mounted at dir.
	Usage func(dir string) (size, free uint64, mounted bool)
	// Background starts a job of this program in its own unit.
	Background func(ctx context.Context, unit, description string, args ...string) error
	// Owner of a file on the pool for an owner in an image, Busy ports: nil
	// for the real ones (tests).
	Owner func(uid, gid int) (int, int)
	Busy  func() map[string]bool
	// Settle: how long an app must run to count as started.
	Settle time.Duration
	// Policy of signatures for the images of apps: the one of the system lets
	// only signed Kinolune OS through (DIST-002).
	Policy string
	// Ranges are /etc/subuid and /etc/subgid.
	Ranges []string
	// ImageRoom: free bytes where Podman keeps images; nil for the real one.
	ImageRoom func() uint64
	Log       *slog.Logger
}

// Refused is an answer to a request; the code goes to the page.
type Refused struct {
	Code  string
	Value string
}

func (r *Refused) Error() string { return strings.TrimSpace(r.Code + " " + r.Value) }

func refuse(code, value string) error { return &Refused{Code: code, Value: value} }

// Invalid: the record has problems.
type Invalid struct{ Problems []Problem }

func (i *Invalid) Error() string { return i.Problems[0].Error() }

const (
	beforePrefix = ".before-" // the data before an update
	badPrefix    = ".bad-"    // the data of a version that did not start
	movingPrefix = ".moving-"
	erasePrefix  = ".erase-"
	recordName   = "app.json" // the record next to the data
	maxApps      = 50
	imageSpare   = 4 << 30 // must be free on the system disk to fetch
	poolSpare    = 1 << 30
)

// Jobs is the argument of the helper that does the job of an app.
const Jobs = "app-job"

func jobUnit(id string) string { return "kinolune-appjob-" + id + ".service" }

// --- records ------------------------------------------------------------------------------

func (m *Manager) record(id string) string { return filepath.Join(m.Render.State, id+".json") }

// Load one app.
func (m *Manager) Load(id string) (App, error) {
	var a App
	if !ValidID(id) {
		return a, refuse("not_found", "")
	}
	b, err := os.ReadFile(m.record(id))
	if errors.Is(err, fs.ErrNotExist) {
		return a, refuse("not_found", "")
	}
	if err != nil {
		return a, err
	}
	if err := json.Unmarshal(b, &a); err != nil || a.ID != id {
		return a, fmt.Errorf("record of the app %s: %w", id, errors.Join(err, errors.New("damaged")))
	}
	return a, nil
}

// All apps by id. A damaged record is told in the log: the others go on.
func (m *Manager) All() []App {
	names, _ := filepath.Glob(filepath.Join(m.Render.State, "*.json"))
	slices.Sort(names)
	out := []App{}
	for _, n := range names {
		a, err := m.Load(strings.TrimSuffix(filepath.Base(n), ".json"))
		if err != nil {
			m.log().Error("apps", "err", err)
			continue
		}
		out = append(out, a)
	}
	return out
}

// save the record, and a copy beside the data: the disks may go to another
// computer.
func (m *Manager) save(a App) error {
	b, err := json.MarshalIndent(a, "", "  ")
	if err != nil {
		return err
	}
	if err := samba.WriteAtomic(m.record(a.ID), b, 0o600); err != nil {
		return err
	}
	if dir := m.Render.Dir(a.Pool, a.ID); m.there(a.Pool) {
		if fi, err := os.Lstat(dir); err == nil && fi.IsDir() {
			if err := samba.WriteAtomic(filepath.Join(dir, recordName), b, 0o600); err != nil {
				m.log().Warn("the record beside the data", "app", a.ID, "err", err)
			}
		}
	}
	return nil
}

func (m *Manager) log() *slog.Logger {
	if m.Log != nil {
		return m.Log
	}
	return slog.New(slog.DiscardHandler)
}

func (m *Manager) locked(f func() error) error {
	if err := os.MkdirAll(filepath.Dir(m.Lock), 0o755); err != nil {
		return err
	}
	lf, err := os.OpenFile(m.Lock, os.O_RDWR|os.O_CREATE|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return err
	}
	defer lf.Close()
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	return f()
}

// change the record under the lock; the job of the app and requests of
// people meet only here.
func (m *Manager) change(id string, f func(a *App) error) (App, error) {
	var out App
	err := m.locked(func() error {
		a, err := m.Load(id)
		if err != nil {
			return err
		}
		if err := f(&a); err != nil {
			return err
		}
		out = a
		return m.save(a)
	})
	return out, err
}

func (m *Manager) there(pool string) bool {
	_, _, mounted := m.Usage(filepath.Join(m.Render.Pools, pool))
	return mounted
}

// --- what people see ----------------------------------------------------------------------

// Status of an app now.
type Status struct {
	// State: running, starting, restarting (it falls and is started again),
	// stopped, away (its pool is not there).
	State string `json:"state"`
	// Memory in bytes and CPU in nanoseconds since the start, of all
	// containers.
	Memory   int64                    `json:"memory"`
	CPU      int64                    `json:"cpu"`
	Services map[string]ServiceStatus `json:"services"`
}

// ServiceStatus of one container.
type ServiceStatus struct {
	State    string `json:"state"`
	Memory   int64  `json:"memory"`
	CPU      int64  `json:"cpu"`
	Restarts int    `json:"restarts,omitempty"`
}

// View is an app for the page.
type View struct {
	App
	Status Status `json:"status"`
}

// List of the apps with their states, without secrets.
func (m *Manager) List(ctx context.Context) []View {
	all := m.All()
	units := m.units(ctx, all)
	out := make([]View, 0, len(all))
	for _, a := range all {
		out = append(out, View{App: a.Hide(), Status: m.status(a, units)})
	}
	return out
}

func (m *Manager) units(ctx context.Context, all []App) map[string]map[string]string {
	var names []string
	for _, a := range all {
		for _, s := range a.Services {
			names = append(names, a.ServiceUnit(s.Name))
		}
	}
	out := map[string]map[string]string{}
	if len(names) == 0 {
		return out
	}
	text, _ := m.Run.Run(ctx, "", "systemctl", append([]string{"show",
		"--property=Id,LoadState,ActiveState,SubState,NRestarts,MemoryCurrent,CPUUsageNSec,ActiveEnterTimestampMonotonic"}, names...)...)
	for _, block := range strings.Split(text, "\n\n") {
		p := map[string]string{}
		for _, l := range strings.Split(block, "\n") {
			if k, v, ok := strings.Cut(l, "="); ok {
				p[k] = v
			}
		}
		if p["Id"] != "" {
			out[p["Id"]] = p
		}
	}
	return out
}

func number(s string) int64 { // "[not set]" and the maximum are nothing
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		return 0
	}
	return n
}

func (m *Manager) status(a App, units map[string]map[string]string) Status {
	st := Status{Services: map[string]ServiceStatus{}}
	count := map[string]int{}
	for _, s := range a.Services {
		p := units[a.ServiceUnit(s.Name)]
		x := ServiceStatus{State: "stopped", Memory: number(p["MemoryCurrent"]), CPU: number(p["CPUUsageNSec"]), Restarts: int(number(p["NRestarts"]))}
		switch p["ActiveState"] {
		case "active", "reloading":
			x.State = "running"
		case "activating":
			x.State = "starting"
			if x.Restarts > 0 {
				x.State = "restarting"
			}
		case "failed":
			x.State = "restarting"
		}
		count[x.State]++
		st.Memory += x.Memory
		st.CPU += x.CPU
		st.Services[s.Name] = x
	}
	switch {
	case !m.there(a.Pool):
		st.State = "away"
	case count["restarting"] > 0:
		st.State = "restarting"
	case count["starting"] > 0:
		st.State = "starting"
	case count["running"] == len(a.Services):
		st.State = "running"
	case count["running"] > 0:
		st.State = "starting"
	default:
		st.State = "stopped"
	}
	return st
}

// Left is an app whose data is on a pool and that is not installed here.
type Left struct {
	Pool    string    `json:"pool"`
	ID      string    `json:"id"`
	Title   string    `json:"title"`
	Catalog string    `json:"catalog,omitempty"`
	Created time.Time `json:"created"`
}

// Leftovers on the pools: removed with the data kept, or from another
// computer.
func (m *Manager) Leftovers() []Left {
	out := []Left{}
	known := map[string]bool{}
	for _, a := range m.All() {
		known[a.Pool+"/"+a.ID] = true
		known[a.MoveTo+"/"+a.ID] = true
	}
	for _, p := range m.Pools() {
		if !m.there(p) {
			continue
		}
		entries, _ := os.ReadDir(filepath.Join(m.Render.Pools, p, "apps"))
		for _, e := range entries {
			if !e.IsDir() || !ValidID(e.Name()) || known[p+"/"+e.Name()] {
				continue
			}
			if a, err := m.leftover(p, e.Name()); err == nil {
				out = append(out, Left{Pool: p, ID: a.ID, Title: a.Title, Catalog: a.Catalog, Created: a.Created})
			}
		}
	}
	return out
}

func (m *Manager) leftover(pool, id string) (App, error) {
	var a App
	b, err := os.ReadFile(filepath.Join(m.Render.Dir(pool, id), recordName))
	if err != nil {
		return a, err
	}
	if err := json.Unmarshal(b, &a); err != nil {
		return a, err
	}
	if a.ID != id {
		return a, errors.New("another app")
	}
	a.Pool, a.State = pool, State{}
	return a, nil
}

// --- requests -----------------------------------------------------------------------------

// Taken ports of other apps and of programs that listen, "8080/tcp".
func (m *Manager) taken(except string) map[string]string {
	out := map[string]string{}
	mine := map[string]bool{}
	for _, a := range m.All() {
		for _, s := range a.Services {
			for _, p := range s.Ports {
				key := fmt.Sprintf("%d/%s", p.Host, p.Protocol())
				if a.ID == except {
					mine[key] = true
				} else {
					out[key] = a.Title
				}
			}
		}
	}
	busy := m.Busy
	if busy == nil {
		busy = listening
	}
	for key := range busy() {
		if out[key] == "" && !mine[key] {
			out[key] = "system"
		}
	}
	for _, p := range ReservedPorts {
		for _, proto := range []string{"tcp", "udp"} {
			if key := fmt.Sprintf("%d/%s", p, proto); out[key] == "" {
				out[key] = "system"
			}
		}
	}
	return out
}

// listening ports of this computer.
func listening() map[string]bool {
	out := map[string]bool{}
	for _, f := range []string{"tcp", "tcp6", "udp", "udp6"} {
		b, err := os.ReadFile("/proc/net/" + f)
		if err != nil {
			continue
		}
		for _, l := range strings.Split(string(b), "\n")[1:] {
			w := strings.Fields(l)
			if len(w) < 4 || strings.HasPrefix(f, "tcp") && w[3] != "0A" {
				continue
			}
			_, port, _ := strings.Cut(w[1], ":")
			if n, err := strconv.ParseUint(port, 16, 16); err == nil {
				out[fmt.Sprintf("%d/%s", n, f[:3])] = true
			}
		}
	}
	return out
}

// Ports gives every port that is taken the next free one. It is for apps of
// the catalog: in a person's own file a port was meant.
func (m *Manager) ports(a *App) {
	taken := m.taken(a.ID)
	moved := map[int]int{}
	for i := range a.Services {
		for j := range a.Services[i].Ports {
			p := &a.Services[i].Ports[j]
			was := p.Host
			if to, ok := moved[was]; ok { // tcp and udp stay together
				p.Host = to
				continue
			}
			for p.Host < 65535 && (taken[fmt.Sprintf("%d/tcp", p.Host)] != "" || taken[fmt.Sprintf("%d/udp", p.Host)] != "") {
				p.Host++
			}
			moved[was] = p.Host
			for _, proto := range []string{"tcp", "udp"} {
				taken[fmt.Sprintf("%d/%s", p.Host, proto)] = a.Title
			}
		}
	}
	if a.Web != nil {
		if to, ok := moved[a.Web.Port]; ok {
			a.Web.Port = to
		}
	}
}

// place of a folder by its one name: the media of a pool is also seen inside
// the media folder of the system, where a mount of the folder would show it
// empty.
func (m *Manager) place(folder string) string {
	rest, ok := strings.CutPrefix(folder, m.Roots.Media+"/")
	if !ok {
		return folder
	}
	first, more, _ := strings.Cut(rest, "/")
	if slices.Contains(m.Pools(), first) {
		return filepath.Join(m.Render.Pools, first, "media", more)
	}
	return folder
}

// check everything about a record that will run; under the lock.
func (m *Manager) check(a *App) error {
	for i := range a.Services {
		for j := range a.Services[i].Mounts {
			if f := &a.Services[i].Mounts[j].Folder; *f != "" {
				*f = m.place(*f)
			}
		}
	}
	problems := a.Check(m.Roots)
	taken := m.taken(a.ID)
	for _, s := range a.Services {
		for j, p := range s.Ports {
			if who := taken[fmt.Sprintf("%d/%s", p.Host, p.Protocol())]; who != "" && !slices.Contains(ReservedPorts, p.Host) {
				problems = append(problems, Problem{Where: fmt.Sprintf("services.%s.ports.%d", s.Name, j), Code: "port_taken", Value: fmt.Sprintf("%d %s", p.Host, who), Fatal: true})
			}
		}
		for j, x := range s.Mounts {
			if x.Folder == "" || !m.Roots.Allowed(x.Folder) {
				continue
			}
			if f, err := openFolder(x.Folder); err != nil {
				problems = append(problems, Problem{Where: fmt.Sprintf("services.%s.mounts.%d", s.Name, j), Code: "folder_gone", Value: x.Folder, Fatal: true})
			} else {
				f.Close()
			}
		}
	}
	if len(problems) > 0 {
		return &Invalid{Problems: problems}
	}
	return nil
}

func (m *Manager) pool(pool string) error {
	if !slices.Contains(m.Pools(), pool) {
		return refuse("no_pool", pool)
	}
	if !m.there(pool) {
		return refuse("pool_away", pool)
	}
	return nil
}

// Install an app. Its id is made here; ports of a catalog app move to free
// ones.
func (m *Manager) Install(ctx context.Context, a App) (App, error) {
	err := m.locked(func() error {
		if err := m.pool(a.Pool); err != nil {
			return err
		}
		all := m.All()
		if len(all) >= maxApps {
			return refuse("too_many", "")
		}
		a.ID = MakeID(a.Title, func(id string) bool {
			if slices.ContainsFunc(all, func(x App) bool { return x.ID == id }) {
				return true
			}
			_, err := os.Lstat(m.Render.Dir(a.Pool, id))
			return err == nil
		})
		a.Created, a.Autostart, a.Stopped = time.Now().UTC().Truncate(time.Second), true, false
		a.State = State{Phase: PhaseInstalling}
		if a.Catalog != "" {
			m.ports(&a)
		}
		if err := m.check(&a); err != nil {
			return err
		}
		return m.save(a)
	})
	if err != nil {
		return App{}, err
	}
	return a.Hide(), m.startJob(ctx, a)
}

// Adopt installs an app again from the data that is on a pool.
func (m *Manager) Adopt(ctx context.Context, pool, id string) (App, error) {
	var a App
	err := m.locked(func() (err error) {
		if err := m.pool(pool); err != nil {
			return err
		}
		if !ValidID(id) {
			return refuse("not_found", "")
		}
		if _, err := m.Load(id); err == nil {
			return refuse("name_taken", id)
		}
		if a, err = m.leftover(pool, id); err != nil {
			return refuse("not_found", "")
		}
		a.State = State{Phase: PhaseInstalling}
		// Its folders may be of another computer, its port may be taken: what
		// does not fit is left out, and the page tells to choose again.
		m.ports(&a)
		if err := m.check(&a); err != nil {
			return err
		}
		return m.save(a)
	})
	if err != nil {
		return App{}, err
	}
	return a.Hide(), m.startJob(ctx, a)
}

func (m *Manager) startJob(ctx context.Context, a App) error {
	// The job before writes that it is done and then ends: a quick next
	// request may come between.
	for range 50 {
		if out, _ := m.Run.Run(ctx, "", "systemctl", "show", "--property=ActiveState", "--value", jobUnit(a.ID)); strings.TrimSpace(out) != "active" {
			break
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(200 * time.Millisecond):
		}
	}
	return m.Background(ctx, jobUnit(a.ID), "Kinolune OS app: "+strings.ReplaceAll(a.Title, "%", "%%"), Jobs, a.ID)
}

// begin a job of an app that has none.
func (m *Manager) begin(ctx context.Context, id, phase string, f func(a *App) error) (App, error) {
	a, err := m.change(id, func(a *App) error {
		if a.Phase != "" {
			return refuse("busy", a.Phase)
		}
		if phase != PhaseRemoving {
			if err := m.pool(a.Pool); err != nil {
				return err
			}
		}
		if err := f(a); err != nil {
			return err
		}
		a.Phase, a.Step, a.Error, a.Detail, a.Done, a.Of = phase, "", "", "", 0, 0
		return nil
	})
	if err != nil {
		return App{}, err
	}
	return a.Hide(), m.startJob(ctx, a)
}

// Set changes an app: limits, ports, folders, variables, images.
func (m *Manager) Set(ctx context.Context, a App) (App, error) {
	return m.begin(ctx, a.ID, PhaseInstalling, func(was *App) error {
		a.Keep(*was)
		a.Catalog, a.Pool, a.Created, a.Autostart, a.Stopped, a.State = was.Catalog, was.Pool, was.Created, was.Autostart, was.Stopped, was.State
		// Other images: the way back is to this record no longer.
		for _, s := range a.Services {
			if s.Digest == "" {
				a.Before, a.BeforeAt = nil, time.Time{}
			}
		}
		if err := m.check(&a); err != nil {
			return err
		}
		*was = a
		return nil
	})
}

// Update to the images that the tags name today.
func (m *Manager) Update(ctx context.Context, id string) (App, error) {
	return m.begin(ctx, id, PhaseUpdating, func(*App) error { return nil })
}

// Undo the last update, with the data of that time.
func (m *Manager) Undo(ctx context.Context, id string) (App, error) {
	return m.begin(ctx, id, PhaseUndoing, func(a *App) error {
		if len(a.Before) == 0 {
			return refuse("no_before", "")
		}
		return nil
	})
}

// Move the data to another pool.
func (m *Manager) Move(ctx context.Context, id, pool string) (App, error) {
	return m.begin(ctx, id, PhaseMoving, func(a *App) error {
		if a.Pool == pool {
			return refuse("same_pool", pool)
		}
		if err := m.pool(pool); err != nil {
			return err
		}
		if _, err := os.Lstat(m.Render.Dir(pool, id)); err == nil {
			return refuse("files_there", pool)
		}
		a.MoveTo = pool
		return nil
	})
}

// Remove an app; its data stays on the pool unless erase.
func (m *Manager) Remove(ctx context.Context, id string, erase bool) error {
	_, err := m.begin(ctx, id, PhaseRemoving, func(a *App) error {
		if erase && !m.there(a.Pool) {
			return refuse("pool_away", a.Pool)
		}
		a.Erase = erase
		return nil
	})
	return err
}

// Power starts or stops an app.
func (m *Manager) Power(ctx context.Context, id string, on bool) (App, error) {
	a, err := m.change(id, func(a *App) error {
		if a.Phase != "" {
			return refuse("busy", a.Phase)
		}
		if on {
			if err := m.pool(a.Pool); err != nil {
				return err
			}
			a.Error, a.Detail = "", ""
		}
		a.Stopped = !on
		return nil
	})
	if err != nil {
		return App{}, err
	}
	if on {
		err = m.up(ctx, a)
	} else {
		err = m.down(ctx, a, false)
	}
	return a.Hide(), err
}

// SetAutostart with the computer.
func (m *Manager) SetAutostart(ctx context.Context, id string, on bool) (App, error) {
	a, err := m.change(id, func(a *App) error {
		if a.Phase != "" {
			return refuse("busy", a.Phase)
		}
		a.Autostart = on
		return nil
	})
	if err != nil {
		return App{}, err
	}
	return a.Hide(), m.enable(ctx, a)
}

// Secrets of an app, for the person who gave the password.
func (m *Manager) Secrets(id string) (map[string]string, error) {
	a, err := m.Load(id)
	if err != nil {
		return nil, err
	}
	out := map[string]string{}
	for _, s := range a.Services {
		for _, e := range s.Env {
			if e.Secret {
				out[s.Name+"/"+e.Name] = e.Value
			}
		}
	}
	return out, nil
}

// Line of a log.
type Line struct {
	At      time.Time `json:"at"`
	Service string    `json:"service"`
	Text    string    `json:"text"`
}

// Logs are the last lines of an app, or of one service.
func (m *Manager) Logs(ctx context.Context, id, service string, n int) ([]Line, error) {
	a, err := m.Load(id)
	if err != nil {
		return nil, err
	}
	args := []string{"--output=json", "--no-pager", "--lines=" + strconv.Itoa(min(max(n, 1), 1000))}
	for _, s := range a.Services {
		if service == "" || s.Name == service {
			args = append(args, "CONTAINER_NAME="+a.container(s.Name))
		}
	}
	if len(args) == 3 {
		return nil, refuse("not_found", "")
	}
	text, err := m.Run.Run(ctx, "", "journalctl", args...)
	if err != nil {
		return nil, err
	}
	out := []Line{}
	for _, l := range strings.Split(text, "\n") {
		var x struct {
			At   string          `json:"__REALTIME_TIMESTAMP"`
			Name string          `json:"CONTAINER_NAME"`
			Text json.RawMessage `json:"MESSAGE"`
			Unit string          `json:"_SYSTEMD_UNIT"`
		}
		if json.Unmarshal([]byte(l), &x) != nil {
			continue
		}
		// Podman writes its own events with the same name.
		var msg string
		if json.Unmarshal(x.Text, &msg) != nil {
			var raw []byte // not text: journald gives numbers
			var nums []int
			if json.Unmarshal(x.Text, &nums) != nil {
				continue
			}
			for _, v := range nums {
				raw = append(raw, byte(v))
			}
			msg = strings.ToValidUTF8(string(raw), "�")
		}
		out = append(out, Line{At: time.UnixMicro(number(x.At)).UTC(), Service: strings.TrimPrefix(x.Name, a.unit()+"."), Text: plain(msg)})
	}
	return out, nil
}

// plain text without the colours of a terminal.
func plain(s string) string {
	var b strings.Builder
	esc := 0
	for _, r := range s {
		switch {
		case r == 0x1b:
			esc = 1
		case esc == 1:
			if esc = 0; r == '[' {
				esc = 2
			}
		case esc == 2:
			if r >= '@' && r <= '~' {
				esc = 0
			}
		case r == '\t' || r >= ' ' && r != 0x7f:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// --- units --------------------------------------------------------------------------------

// write the units of an app and let systemd read them.
func (m *Manager) write(ctx context.Context, a App) error {
	dir := filepath.Join(m.Render.Quadlets, a.ID)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	env := filepath.Join(m.Render.State, a.ID)
	if err := os.MkdirAll(env, 0o700); err != nil {
		return err
	}
	keep := map[string]bool{}
	for _, f := range m.Render.Render(a) {
		mode := os.FileMode(0o644)
		if f.Secret {
			mode = 0o600
		}
		if err := samba.WriteAtomic(f.Path, []byte(f.Text), mode); err != nil {
			return err
		}
		keep[f.Path] = true
	}
	for _, d := range []string{dir, env} { // of services that are no more
		names, _ := os.ReadDir(d)
		for _, n := range names {
			if p := filepath.Join(d, n.Name()); !keep[p] {
				_ = os.Remove(p)
			}
		}
	}
	_, err := m.Run.Run(ctx, "", "systemctl", "daemon-reload")
	return err
}

func (m *Manager) enable(ctx context.Context, a App) error {
	verb := "disable"
	if a.Autostart && !a.Stopped {
		verb = "enable"
	}
	_, err := m.Run.Run(ctx, "", "systemctl", verb, a.Target())
	return err
}

func (m *Manager) serviceUnits(a App) []string {
	var out []string
	for _, s := range a.Services {
		out = append(out, a.ServiceUnit(s.Name))
	}
	return out
}

func (m *Manager) up(ctx context.Context, a App) error {
	if err := m.enable(ctx, a); err != nil {
		return err
	}
	_, _ = m.Run.Run(ctx, "", "systemctl", append([]string{"reset-failed"}, m.serviceUnits(a)...)...)
	_, err := m.Run.Run(ctx, "", "systemctl", "start", "--no-block", a.Target())
	return err
}

func (m *Manager) down(ctx context.Context, a App, wait bool) error {
	if err := m.enable(ctx, a); err != nil && !wait {
		return err
	}
	args := []string{"stop"}
	if !wait {
		args = append(args, "--no-block")
	}
	_, err := m.Run.Run(ctx, "", "systemctl", append(append(args, a.Target(), a.foldersUnit()), m.serviceUnits(a)...)...)
	return err
}

const (
	startFor   = 15 * time.Minute
	maxFalls   = 4
	detailSize = 600
)

// ready waits until all containers run and keep running.
func (m *Manager) ready(ctx context.Context, a App) error {
	deadline := time.Now().Add(startFor)
	var since time.Time
	for {
		units := m.units(ctx, []App{a})
		st := m.status(a, units)
		falls := 0
		for _, s := range st.Services {
			falls = max(falls, s.Restarts)
		}
		switch {
		case st.State == "running":
			if since.IsZero() {
				since = time.Now()
			}
			if time.Since(since) >= m.Settle {
				return nil
			}
		default:
			since = time.Time{}
		}
		for _, u := range units {
			if u["LoadState"] != "" && u["LoadState"] != "loaded" {
				return fmt.Errorf("%s: %s", u["Id"], u["LoadState"]) // Quadlet did not take the file
			}
		}
		if falls >= maxFalls || time.Now().After(deadline) {
			return errors.New(m.lastWords(ctx, a, st))
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(min(2*time.Second, m.Settle/2+time.Millisecond)):
		}
	}
}

// lastWords of the container that does not start.
func (m *Manager) lastWords(ctx context.Context, a App, st Status) string {
	for _, s := range a.Services {
		if st.Services[s.Name].State == "running" {
			continue
		}
		lines, _ := m.Logs(ctx, a.ID, s.Name, 12)
		var b strings.Builder
		fmt.Fprintf(&b, "%s:", s.Name)
		for _, l := range lines {
			b.WriteString("\n" + l.Text)
		}
		out := b.String()
		if len(out) > detailSize {
			out = s.Name + ": …" + strings.ToValidUTF8(out[len(out)-detailSize:], "")
		}
		return out
	}
	return ""
}

// --- jobs ---------------------------------------------------------------------------------

// failure of a job with its reason for the page.
type failure struct {
	why string
	err error
}

func (f *failure) Error() string { return f.why + ": " + f.err.Error() }
func (f *failure) Unwrap() error { return f.err }

func why(code string, err error) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, syscall.ENOSPC) || strings.Contains(err.Error(), "no space left on device") {
		code = ErrNoRoom
	}
	return &failure{code, err}
}

// Job does what the record of the app asks for. It is cut off by a power
// cut or a stop at any line, and begins again.
func (m *Manager) Job(ctx context.Context, id string) error {
	a, err := m.Load(id)
	if err != nil {
		return err
	}
	if a.Phase == "" {
		return nil
	}
	if a.Phase != PhaseRemoving {
		if err := m.waitPool(ctx, a.Pool); err != nil {
			return m.finish(ctx, a, why(ErrPoolAway, err))
		}
	}
	switch a.Phase {
	case PhaseInstalling:
		err = m.install(ctx, &a)
	case PhaseUpdating:
		err = m.update(ctx, &a)
	case PhaseUndoing:
		if err = m.undo(ctx, &a); err == nil {
			err = why(ErrStart, m.startAgain(ctx, a))
		}
	case PhaseMoving:
		err = m.move(ctx, &a)
	case PhaseRemoving:
		return m.remove(ctx, a)
	default:
		err = fmt.Errorf("unknown phase %q", a.Phase)
	}
	return m.finish(ctx, a, err)
}

func (m *Manager) finish(ctx context.Context, a App, err error) error {
	if ctx.Err() != nil {
		return ctx.Err() // it goes on after the start
	}
	code, detail := "", ""
	if err != nil {
		code, detail = ErrFailed, err.Error()
		var f *failure
		if errors.As(err, &f) {
			code, detail = f.why, f.err.Error()
		}
		m.log().Error("app", "id", a.ID, "phase", a.Phase, "why", code, "err", err)
	}
	if len(detail) > 2*detailSize {
		detail = strings.ToValidUTF8(detail[:2*detailSize], "")
	}
	_, e := m.change(a.ID, func(x *App) error {
		x.Phase, x.Step, x.MoveTo, x.Done, x.Of, x.Error, x.Detail = "", "", "", 0, 0, code, detail
		return nil
	})
	m.tidyPool(ctx, a.Pool)
	return errors.Join(err, e)
}

func (m *Manager) waitPool(ctx context.Context, pool string) error {
	for end := time.Now().Add(5 * time.Minute); !m.there(pool); {
		if m.Settle < time.Second || time.Now().After(end) {
			return fmt.Errorf("the pool %s is not mounted", pool)
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(5 * time.Second):
		}
	}
	return nil
}

func (m *Manager) imageRoom() uint64 {
	if m.ImageRoom != nil {
		return m.ImageRoom()
	}
	var st syscall.Statfs_t
	if syscall.Statfs("/var/lib/containers", &st) != nil && syscall.Statfs("/var/lib", &st) != nil {
		return 0
	}
	return st.Bavail * uint64(st.Bsize)
}

// fetch the images without a digest (or all, with fresh) and write the
// digests into services. It changes nothing that runs.
func (m *Manager) fetch(ctx context.Context, a App, services []Service, fresh bool) (changed bool, err error) {
	if free := m.imageRoom(); free < imageSpare {
		return false, why(ErrNoRoom, fmt.Errorf("%d bytes free on the system disk", free))
	}
	for i := range services {
		s := &services[i]
		if _, err := m.change(a.ID, func(x *App) error { x.Done, x.Of = i, len(services); return nil }); err != nil {
			return false, err
		}
		digest := s.Digest
		if digest == "" || fresh {
			if digest, err = m.Registry.Digest(ctx, s.Image); err != nil {
				return false, why(ErrImage, err)
			}
		}
		at := repository(s.Image) + "@" + digest
		if _, err := m.Run.Run(ctx, "", "podman", "image", "exists", at); err != nil {
			if _, err := m.Run.Run(ctx, "", "podman", "pull", "--quiet", "--retry=5", "--signature-policy="+m.Policy, at); err != nil {
				return false, why(ErrImage, err)
			}
		}
		if digest != s.Digest {
			s.Digest, changed = digest, true
		}
	}
	return changed, nil
}

// repository of an image: its name without a tag.
func repository(image string) string {
	full, _, _ := strings.Cut(FullImage(image), "@")
	if i := strings.LastIndex(full, ":"); i > strings.LastIndex(full, "/") {
		full = full[:i]
	}
	return full
}

// ranges of user numbers for containers. The files are of the computer, not of
// the image: a system that was installed before has them without our line.
// The range is after FileOwner, before the numbers systemd keeps (0x7FFE0000)
// and under 2^31: some programs take more for negative. Room for 2046
// containers.
func (m *Manager) ranges() error {
	for _, p := range m.Ranges {
		b, err := os.ReadFile(p)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		if slices.ContainsFunc(strings.Split(string(b), "\n"), func(l string) bool { return strings.HasPrefix(l, "containers:") }) {
			continue
		}
		if len(b) > 0 && b[len(b)-1] != '\n' {
			b = append(b, '\n')
		}
		if err := samba.WriteAtomic(p, append(b, "containers:1879179264:268173312\n"...), 0o644); err != nil {
			return err
		}
	}
	return nil
}

func (m *Manager) install(ctx context.Context, a *App) error {
	if err := m.ranges(); err != nil {
		return err
	}
	services := slices.Clone(a.Services)
	if _, err := m.fetch(ctx, *a, services, false); err != nil {
		return err
	}
	x, err := m.change(a.ID, func(x *App) error { x.Services = services; return nil })
	if err != nil {
		return err
	}
	*a = x
	if err := m.data(ctx, *a); err != nil {
		return why(ErrFailed, err)
	}
	// Once more, now there is a place beside the data.
	if _, err := m.change(a.ID, func(*App) error { return nil }); err != nil {
		return err
	}
	_ = m.down(ctx, *a, true)
	return why(ErrStart, m.startAgain(ctx, *a))
}

// startAgain writes the units; unless a person has stopped the app it starts
// and has to keep running.
func (m *Manager) startAgain(ctx context.Context, a App) error {
	if err := m.write(ctx, a); err != nil {
		return err
	}
	if a.Stopped {
		return m.enable(ctx, a)
	}
	if err := m.up(ctx, a); err != nil {
		return err
	}
	return m.ready(ctx, a)
}

// data makes the folders of the app. A new one begins with what the image
// has there, as a volume of Docker does.
func (m *Manager) data(ctx context.Context, a App) error {
	apps := filepath.Join(m.Render.Pools, a.Pool, "apps")
	if _, err := os.Lstat(apps); errors.Is(err, fs.ErrNotExist) { // a pool of an earlier version
		if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "create", apps); err != nil {
			return err
		}
	}
	if err := os.Chmod(apps, 0o700); err != nil {
		return err
	}
	dir := m.Render.Dir(a.Pool, a.ID)
	if _, err := os.Lstat(dir); errors.Is(err, fs.ErrNotExist) {
		if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "create", dir); err != nil {
			return err
		}
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	for _, name := range a.DataDirs() {
		if _, err := root.Lstat(name); err == nil {
			continue
		}
		tmp := movingPrefix + name
		if err := root.RemoveAll(tmp); err != nil {
			return err
		}
		if err := m.seed(ctx, a, name, root, tmp); err != nil {
			return err
		}
		if _, err := os.Lstat("/sys/fs/selinux/enforce"); err == nil {
			if _, err := m.Run.Run(ctx, "", "chcon", "-R", "system_u:object_r:container_file_t:s0", filepath.Join(dir, tmp)); err != nil {
				return err
			}
		}
		if err := root.Rename(tmp, name); err != nil {
			return err
		}
	}
	return nil
}

func (m *Manager) owner(uid, gid int) (int, int) {
	if m.Owner != nil {
		return m.Owner(uid, gid)
	}
	if gid != m.Render.PeopleID {
		gid = FileOwner + gid%ids
	}
	return FileOwner + uid%ids, gid
}

func (m *Manager) seed(ctx context.Context, a App, name string, root *os.Root, tmp string) error {
	for _, s := range a.Services {
		for _, x := range s.Mounts {
			if x.Data != name {
				continue
			}
			image := repository(s.Image) + "@" + s.Digest
			at, err := m.Run.Run(ctx, "", "podman", "image", "mount", image)
			if err != nil {
				return err
			}
			done, err := m.copyImage(ctx, strings.TrimSpace(at), strings.TrimPrefix(x.Target, "/"), root, tmp)
			_, _ = m.Run.Run(ctx, "", "podman", "image", "unmount", image)
			if err != nil || done {
				return err
			}
		}
	}
	if err := root.Mkdir(tmp, 0o755); err != nil {
		return err
	}
	uid, gid := m.owner(0, 0)
	return root.Lchown(tmp, uid, gid)
}

// copyImage copies a folder of an image, if it has one there.
func (m *Manager) copyImage(ctx context.Context, image, src string, root *os.Root, dst string) (bool, error) {
	from, err := os.OpenRoot(image)
	if err != nil {
		return false, err
	}
	defer from.Close()
	fi, err := from.Lstat(src)
	if err != nil || !fi.IsDir() {
		return false, nil // not there, or a link: an empty folder will do
	}
	c := &snapshots.Copier{From: from, To: root, Owner: m.owner}
	if err := c.Copy(ctx, src, dst); err != nil {
		return false, err
	}
	return true, nil
}

const stepSwitch = "switch" // the new version has the data

func (m *Manager) update(ctx context.Context, a *App) error {
	before := filepath.Join(m.Render.Pools, a.Pool, "apps", beforePrefix+a.ID)
	if a.Step == stepSwitch {
		// The power went while the new version was starting. Nobody knows what
		// it has done to the data: back.
		return m.back(ctx, a, errors.New("the computer was switched off during the update"))
	}
	services := slices.Clone(a.Services)
	old := digests(*a)
	changed, err := m.fetch(ctx, *a, services, true)
	if err != nil {
		return err
	}
	if !changed {
		_, err := m.change(a.ID, func(x *App) error { x.Newer = false; return nil })
		return err
	}
	if err := m.down(ctx, *a, true); err != nil {
		return err
	}
	if err := m.dropSubvolume(ctx, before); err != nil {
		return err
	}
	if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "snapshot", "-r", m.Render.Dir(a.Pool, a.ID), before); err != nil {
		return errors.Join(why(ErrFailed, err), m.startAgain(ctx, *a))
	}
	gone := a.Before
	x, err := m.change(a.ID, func(x *App) error {
		x.Before, x.BeforeAt, x.Step, x.Services = old, time.Now().UTC().Truncate(time.Second), stepSwitch, services
		return nil
	})
	if err != nil {
		return err
	}
	*a = x
	if err := m.startAgain(ctx, *a); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return m.back(ctx, a, err)
	}
	if _, err := m.change(a.ID, func(x *App) error { x.Newer, x.Step = false, ""; return nil }); err != nil {
		return err
	}
	m.dropImages(ctx, *a, gone)
	return nil
}

func digests(a App) map[string]string {
	out := map[string]string{}
	for _, s := range a.Services {
		out[s.Name] = s.Digest
	}
	return out
}

// back to the version before, after an update that did not work out.
func (m *Manager) back(ctx context.Context, a *App, because error) error {
	if err := m.undo(ctx, a); err != nil {
		return err
	}
	if err := m.startAgain(ctx, *a); err != nil {
		return why(ErrStart, errors.Join(because, err))
	}
	return why(ErrUndone, because)
}

// undo puts the images and the data of Before in place. Every step may have
// been done already.
func (m *Manager) undo(ctx context.Context, a *App) error {
	if len(a.Before) == 0 {
		return errors.New("nothing to go back to")
	}
	apps := filepath.Join(m.Render.Pools, a.Pool, "apps")
	before, bad, dir := filepath.Join(apps, beforePrefix+a.ID), filepath.Join(apps, badPrefix+a.ID), m.Render.Dir(a.Pool, a.ID)
	if _, err := os.Lstat(before); err != nil {
		return why(ErrFailed, fmt.Errorf("the data of the version before: %w", err))
	}
	if err := m.down(ctx, *a, true); err != nil {
		return err
	}
	if _, err := os.Lstat(bad); errors.Is(err, fs.ErrNotExist) {
		if err := os.Rename(dir, bad); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
	}
	if err := m.dropSubvolume(ctx, dir); err != nil {
		return err
	}
	if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "snapshot", before, dir); err != nil {
		return err
	}
	bads := digests(*a)
	x, err := m.change(a.ID, func(x *App) error {
		x.Services = slices.Clone(x.Services)
		for i := range x.Services {
			if d := x.Before[x.Services[i].Name]; d != "" {
				x.Services[i].Digest = d
			}
		}
		x.Before, x.BeforeAt, x.Step = nil, time.Time{}, ""
		return nil
	})
	if err != nil {
		return err
	}
	*a = x
	if err := m.dropSubvolume(ctx, bad); err != nil {
		m.log().Warn("the data of the undone version stays", "app", a.ID, "err", err)
	}
	if err := m.dropSubvolume(ctx, before); err != nil {
		m.log().Warn("the snapshot stays", "app", a.ID, "err", err)
	}
	m.dropImages(ctx, *a, bads)
	return nil
}

func (m *Manager) dropSubvolume(ctx context.Context, at string) error {
	if _, err := os.Lstat(at); errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	_, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "delete", at)
	return err
}

// dropImages that no app runs or may go back to. Only images we fetched: a
// person may keep others with Podman by hand.
func (m *Manager) dropImages(ctx context.Context, a App, old map[string]string) {
	used := map[string]bool{}
	for _, x := range m.All() {
		for _, s := range x.Services {
			used[s.Digest] = true
			used[x.Before[s.Name]] = true
		}
	}
	for _, s := range a.Services {
		if d := old[s.Name]; d != "" && !used[d] {
			if _, err := m.Run.Run(ctx, "", "podman", "image", "rm", "--ignore", repository(s.Image)+"@"+d); err != nil {
				m.log().Warn("an old image stays", "image", s.Image, "err", err)
			}
		}
	}
}

func (m *Manager) move(ctx context.Context, a *App) error {
	to := a.MoveTo
	if err := m.waitPool(ctx, to); err != nil {
		return why(ErrPoolAway, err)
	}
	old, dir := m.Render.Dir(a.Pool, a.ID), m.Render.Dir(to, a.ID)
	apps := filepath.Dir(dir)
	tmp := filepath.Join(apps, movingPrefix+a.ID)
	if err := m.down(ctx, *a, true); err != nil {
		return err
	}
	if err := m.copyTo(ctx, old, apps, tmp, dir); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		_ = m.dropSubvolume(ctx, tmp)
		return errors.Join(why(ErrFailed, err), m.startAgain(ctx, *a))
	}
	from := a.Pool
	// The snapshot of the last update stays behind: no way back after a move.
	x, err := m.change(a.ID, func(x *App) error {
		x.Pool, x.MoveTo, x.Before, x.BeforeAt = to, "", nil, time.Time{}
		x.Phase = PhaseInstalling // what is left to do is the same
		return nil
	})
	if err != nil {
		return err
	}
	gone := a.Before
	*a = x
	err = why(ErrStart, m.startAgain(ctx, *a))
	if ctx.Err() != nil {
		return ctx.Err()
	}
	for _, at := range []string{old, filepath.Join(m.Render.Pools, from, "apps", beforePrefix+a.ID)} {
		if e := m.dropSubvolume(ctx, at); e != nil {
			m.log().Warn("the old place stays", "app", a.ID, "err", e)
		}
	}
	m.dropImages(ctx, *a, gone)
	return err
}

func (m *Manager) copyTo(ctx context.Context, old, apps, tmp, dir string) error {
	if _, err := os.Lstat(apps); errors.Is(err, fs.ErrNotExist) {
		if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "create", apps); err != nil {
			return err
		}
	}
	if err := os.Chmod(apps, 0o700); err != nil {
		return err
	}
	// Both are of this move, cut off earlier: Move looked that no app was there.
	for _, x := range []string{tmp, dir} {
		if err := m.dropSubvolume(ctx, x); err != nil {
			return err
		}
	}
	if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "create", tmp); err != nil {
		return err
	}
	from, err := os.OpenRoot(old)
	if err != nil {
		return err
	}
	defer from.Close()
	to, err := os.OpenRoot(tmp)
	if err != nil {
		return err
	}
	defer to.Close()
	var total int64
	if err := fs.WalkDir(from.FS(), ".", func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.Type().IsRegular() {
			fi, err := d.Info()
			if err != nil {
				return err
			}
			total += fi.Size()
		}
		return ctx.Err()
	}); err != nil {
		return err
	}
	if _, free, _ := m.Usage(filepath.Dir(apps)); free < uint64(total)+poolSpare {
		return syscall.ENOSPC
	}
	names, err := fs.ReadDir(from.FS(), ".")
	if err != nil {
		return err
	}
	c := &snapshots.Copier{From: from, To: to}
	for _, n := range names {
		if err := c.Copy(ctx, n.Name(), n.Name()); err != nil {
			return err
		}
	}
	if c.Skipped > 0 {
		m.log().Info("special files were left out", "app", filepath.Base(dir), "count", c.Skipped)
	}
	if _, err := m.Run.Run(ctx, "", "btrfs", "filesystem", "sync", filepath.Dir(apps)); err != nil {
		return err
	}
	return os.Rename(tmp, dir)
}

// remove the app; it goes on until everything is gone.
func (m *Manager) remove(ctx context.Context, a App) error {
	a.Stopped = true
	_ = m.down(ctx, a, true)
	for _, d := range []string{filepath.Join(m.Render.Quadlets, a.ID), filepath.Join(m.Render.State, a.ID)} {
		if err := os.RemoveAll(d); err != nil {
			return err
		}
	}
	for _, u := range []string{a.Target(), a.foldersUnit()} {
		if err := os.Remove(filepath.Join(m.Render.Units, u)); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
	}
	if _, err := m.Run.Run(ctx, "", "systemctl", "daemon-reload"); err != nil {
		return err
	}
	_, _ = m.Run.Run(ctx, "", "podman", "network", "rm", "--force", a.unit())
	if m.there(a.Pool) {
		apps := filepath.Join(m.Render.Pools, a.Pool, "apps")
		gone := []string{beforePrefix + a.ID, badPrefix + a.ID}
		if a.Erase {
			gone = append(gone, a.ID)
		}
		for _, n := range gone {
			if err := m.dropSubvolume(ctx, filepath.Join(apps, n)); err != nil {
				return err
			}
		}
	}
	if err := m.locked(func() error { return os.Remove(m.record(a.ID)) }); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	m.dropImages(ctx, a, digests(a))
	m.dropImages(ctx, a, a.Before)
	m.log().Info("app removed", "id", a.ID, "data erased", a.Erase)
	return nil
}

// Tidy goes on with jobs that a restart has cut off, and writes units that an
// update of the system renders differently.
func (m *Manager) Tidy(ctx context.Context) {
	for _, a := range m.All() {
		if a.Phase == "" {
			if m.stale(a) {
				if err := m.write(ctx, a); err != nil {
					m.log().Error("units of an app", "app", a.ID, "err", err)
				}
			}
			continue
		}
		if out, _ := m.Run.Run(ctx, "", "systemctl", "show", "--property=ActiveState", "--value", jobUnit(a.ID)); strings.TrimSpace(out) == "inactive" {
			if err := m.startJob(ctx, a); err != nil {
				m.log().Error("a job does not go on", "app", a.ID, "err", err)
			}
		}
	}
	for _, p := range m.Pools() {
		m.tidyPool(ctx, p)
	}
}

func (m *Manager) stale(a App) bool {
	return slices.ContainsFunc(m.Render.Render(a), func(f File) bool {
		b, err := os.ReadFile(f.Path)
		return err != nil || string(b) != f.Text
	})
}

// tidyPool drops subvolumes that no record knows.
func (m *Manager) tidyPool(ctx context.Context, pool string) {
	if !m.there(pool) {
		return
	}
	apps := filepath.Join(m.Render.Pools, pool, "apps")
	entries, _ := os.ReadDir(apps)
	// The records after the names: a job that has just begun is known then.
	known := map[string]App{}
	for _, a := range m.All() {
		known[a.ID] = a
	}
	for _, e := range entries {
		for _, prefix := range []string{beforePrefix, badPrefix, movingPrefix} {
			id, ok := strings.CutPrefix(e.Name(), prefix)
			if !ok || !ValidID(id) {
				continue
			}
			a, here := known[id]
			if here && (a.Phase != "" || prefix == beforePrefix && len(a.Before) > 0 && a.Pool == pool) {
				continue
			}
			if err := m.dropSubvolume(ctx, filepath.Join(apps, e.Name())); err != nil {
				m.log().Error("erasing", "pool", pool, "err", err)
			}
		}
	}
}

// LookForNewer asks the registries about every app.
func (m *Manager) LookForNewer(ctx context.Context) {
	for _, a := range m.All() {
		newer := false
		for _, s := range a.Services {
			d, err := m.Registry.Digest(ctx, s.Image)
			if err != nil {
				m.log().Warn("looking for a newer version", "app", a.ID, "err", err)
				continue
			}
			newer = newer || s.Digest != "" && d != s.Digest
		}
		if newer != a.Newer {
			if _, err := m.change(a.ID, func(x *App) error { x.Newer = newer; return nil }); err != nil {
				m.log().Error("apps", "err", err)
			}
		}
	}
}

// uses tells whether an app has its data or a folder on the pool.
func (m *Manager) uses(a App, pool string) bool {
	if a.Pool == pool || a.MoveTo == pool {
		return true
	}
	return slices.ContainsFunc(a.Folders(), func(f string) bool {
		return strings.HasPrefix(f, filepath.Join(m.Render.Pools, pool)+"/")
	})
}

// OnPool: the titles of the apps that use the pool.
func (m *Manager) OnPool(pool string) []string {
	out := []string{}
	for _, a := range m.All() {
		if m.uses(a, pool) {
			out = append(out, a.Title)
		}
	}
	return out
}

// OffPool stops the apps of a pool that is about to go; back starts them
// again when it stays.
func (m *Manager) OffPool(ctx context.Context, pool string) (back func(), err error) {
	var stopped []App
	back = func() {
		for _, a := range stopped {
			if err := m.up(context.WithoutCancel(ctx), a); err != nil {
				m.log().Error("an app does not start again", "app", a.ID, "err", err)
			}
		}
	}
	for _, a := range m.All() {
		if !m.uses(a, pool) {
			continue
		}
		if a.Phase != "" {
			back()
			return func() {}, refuse("app_busy", a.Title)
		}
		// Not through the record: it is on, and starts when the pool is back.
		if _, err := m.Run.Run(ctx, "", "systemctl", append([]string{"stop", a.Target(), a.foldersUnit()}, m.serviceUnits(a)...)...); err != nil {
			back()
			return func() {}, err
		}
		if !a.Stopped {
			stopped = append(stopped, a)
		}
	}
	return back, nil
}

// PoolBack starts the apps of a pool that was connected, maybe under another
// name.
func (m *Manager) PoolBack(ctx context.Context, pool string) {
	for _, l := range m.Leftovers() {
		if l.Pool != pool {
			continue
		}
		if a, err := m.Load(l.ID); err != nil || a.Phase != "" || !a.Created.Equal(l.Created) || m.there(a.Pool) {
			continue
		}
		if a, err := m.change(l.ID, func(a *App) error { a.Pool = pool; return nil }); err != nil {
			m.log().Error("apps", "err", err)
		} else if err := m.write(ctx, a); err != nil {
			m.log().Error("units of an app", "app", a.ID, "err", err)
		}
	}
	for _, a := range m.All() {
		if m.uses(a, pool) && !a.Stopped && a.Phase == "" {
			if err := m.up(ctx, a); err != nil {
				m.log().Error("an app does not start", "app", a.ID, "err", err)
			}
		}
	}
}
