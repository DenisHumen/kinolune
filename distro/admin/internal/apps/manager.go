// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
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
	// Machine is this computer, for the records beside the data.
	Machine string
	// Patience with a registry that does not answer.
	Patience time.Duration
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

// goOn with jobs that ended without a word: killed, or never begun.
func (m *Manager) goOn(ctx context.Context, all []App) {
	for _, a := range all {
		if a.Phase != "" && time.Since(a.Since) > time.Minute && !m.working(ctx, a.ID) {
			if err := m.launch(ctx, a); err != nil {
				m.log().Error("a job does not go on", "app", a.ID, "err", err)
			}
		}
	}
}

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
	m.goOn(ctx, all)
	units := m.units(ctx, all)
	out := make([]View, 0, len(all))
	for _, a := range all {
		v := View{App: a.Hide(), Status: m.status(a, units)}
		if v.Error == "" {
			v.Error, v.Detail = m.held(a, v.Status.State, units[a.foldersUnit()]["ActiveState"])
		}
		v.Source = "" // long, and asked for every few seconds; see Load
		out = append(out, v)
	}
	return out
}

// held: why an app that should run does not. Its containers wait for the unit
// that opens the folders and know nothing of its trouble. Not in the record:
// it is over as soon as the folder is back.
func (m *Manager) held(a App, state, folders string) (code, detail string) {
	if state != "stopped" || a.Stopped || a.Phase != "" || !a.HasData || folders != "failed" && !a.Autostart {
		return "", ""
	}
	if code, at := m.folderGone(a); code != "" {
		return code, at
	}
	if folders == "failed" {
		return ErrStart, a.foldersUnit() + ": failed"
	}
	return "", ""
}

// folderGone: the first folder of the app that cannot be opened now, and
// whether it is the folder or its whole pool that is not there.
func (m *Manager) folderGone(a App) (code, at string) {
	for _, f := range a.Folders() {
		if folderThere(f) {
			continue
		}
		if rest, ok := strings.CutPrefix(f, m.Render.Pools+"/"); ok {
			if pool, _, _ := strings.Cut(rest, "/"); !m.there(pool) {
				return ErrPoolAway, pool
			}
		}
		return ErrFolder, f
	}
	return "", ""
}

func (m *Manager) units(ctx context.Context, all []App) map[string]map[string]string {
	var names []string
	for _, a := range all {
		names = append(names, a.foldersUnit())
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
		// A program that was asked to stop may end with any number.
		if a.Stopped && p["ActiveState"] == "failed" {
			p["ActiveState"] = "inactive"
		}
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
	// Images it runs; Here: it was installed on this computer, and not on
	// another that the disk comes from.
	Images []string `json:"images"`
	Here   bool     `json:"here"`
}

// Leftovers on the pools: removed with the data kept, or from another
// computer.
func (m *Manager) Leftovers() []Left {
	out := []Left{}
	known := map[string]bool{}
	for _, a := range m.All() {
		known[a.Pool+"/"+a.ID] = true
		known[a.MoveTo+"/"+a.ID] = true
		known[a.MoveFrom+"/"+a.ID] = true
	}
	for _, p := range m.Pools() {
		if !m.there(p) {
			continue
		}
		apps, err := m.appsDir(context.Background(), p, false)
		if err != nil {
			continue
		}
		entries, _ := os.ReadDir(apps)
		for _, e := range entries {
			if len(out) >= 4*maxApps {
				break
			}
			if !e.IsDir() || !ValidID(e.Name()) || known[p+"/"+e.Name()] {
				continue
			}
			if a, err := m.leftover(p, e.Name()); err == nil {
				l := Left{Pool: p, ID: a.ID, Title: a.Title, Catalog: a.Catalog, Created: a.Created, Images: []string{}, Here: a.Machine != "" && a.Machine == m.Machine}
				for _, s := range a.Services {
					l.Images = append(l.Images, s.Image)
				}
				out = append(out, l)
			}
		}
	}
	return out
}

// maxRecord bytes of the record beside the data.
const maxRecord = 1 << 20

// leftover trusts nothing: the disk may come from anywhere.
func (m *Manager) leftover(pool, id string) (App, error) {
	var a App
	dir, err := openFolder(m.Render.Dir(pool, id))
	if err != nil {
		return a, err
	}
	defer dir.Close()
	root, err := os.OpenRoot(fmt.Sprintf("/proc/self/fd/%d", dir.Fd()))
	if err != nil {
		return a, err
	}
	defer root.Close()
	usable := func(fi fs.FileInfo, err error) error {
		if err == nil && (!fi.Mode().IsRegular() || fi.Size() > maxRecord) {
			err = errors.New("not a record")
		}
		return err
	}
	if err := usable(root.Lstat(recordName)); err != nil {
		return a, err
	}
	f, err := root.OpenFile(recordName, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return a, err
	}
	defer f.Close()
	if err := usable(f.Stat()); err != nil {
		return a, err
	}
	b, err := io.ReadAll(io.LimitReader(f, maxRecord))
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
	a.follow()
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
	a.follow()
	for i := range a.Services {
		for j := range a.Services[i].Mounts {
			if f := &a.Services[i].Mounts[j].Folder; *f != "" {
				*f = m.place(*f)
			}
		}
	}
	problems := a.Check(m.Roots)
	if len(a.Source) > maxCompose || !utf8.ValidString(a.Source) {
		problems = append(problems, Problem{Where: "source", Code: "too_long", Fatal: true})
	}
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
		a.Machine, a.HasData, a.State = m.Machine, false, State{Phase: PhaseInstalling, Since: time.Now().UTC()}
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
		a.State = State{Phase: PhaseInstalling, Since: time.Now().UTC()}
		// What a disk says is not what a person here has allowed: folders and
		// the video card are given anew. On the computer where they were given
		// only those are left out that are gone. Without a folder the app does
		// not start by itself: a person looks first.
		here := a.Machine != "" && a.Machine == m.Machine
		for i := range a.Services {
			s := &a.Services[i]
			s.GPU = s.GPU && here
			s.Mounts = slices.DeleteFunc(s.Mounts, func(x Mount) bool {
				if x.Folder == "" || here && m.Roots.Allowed(x.Folder) && folderThere(m.place(x.Folder)) {
					return false
				}
				if !slices.Contains(a.LeftOut, x.Folder) {
					a.LeftOut = append(a.LeftOut, x.Folder)
				}
				return true
			})
		}
		a.Machine, a.Stopped = m.Machine, len(a.LeftOut) > 0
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

func folderThere(p string) bool {
	f, err := openFolder(p)
	if err != nil {
		return false
	}
	f.Close()
	return true
}

// working: the unit of the job is there.
func (m *Manager) working(ctx context.Context, id string) bool {
	out, _ := m.Run.Run(ctx, "", "systemctl", "show", "--property=ActiveState", "--value", jobUnit(id))
	state := strings.TrimSpace(out)
	return state != "" && state != "inactive" && state != "failed"
}

// launch the job.
func (m *Manager) launch(ctx context.Context, a App) error {
	// The job before writes that it is done and then ends: a quick next
	// request may come between.
	for end := time.Now().Add(20 * time.Second); m.working(ctx, a.ID) && time.Now().Before(end); {
		if err := pause(ctx, 200*time.Millisecond); err != nil {
			return err
		}
	}
	return m.Background(ctx, jobUnit(a.ID), "Kinolune OS app: "+strings.ReplaceAll(a.Title, "%", "%%"), Jobs, a.ID)
}

// startJob of a phase that was just written. When it cannot begin, the app
// does not stay busy for ever.
func (m *Manager) startJob(ctx context.Context, a App) error {
	err := m.launch(ctx, a)
	if err != nil && ctx.Err() == nil {
		err = errors.Join(err, m.step(&a, func(x *App) { over(x, ErrFailed, err.Error()) }))
	}
	return err
}

// begin a job of an app that has none.
func (m *Manager) begin(ctx context.Context, id, phase string, f func(a *App) error) (App, error) {
	stop := false
	a, err := m.change(id, func(a *App) error {
		if a.Phase != "" {
			// What is only being fetched may go at once.
			if stop = phase == PhaseRemoving && a.Step == stepFetch; !stop {
				return refuse("busy", a.Phase)
			}
		}
		if phase != PhaseRemoving {
			if err := m.pool(a.Pool); err != nil {
				return err
			}
		}
		if err := f(a); err != nil {
			return err
		}
		a.Phase, a.Step, a.Error, a.Detail, a.Done, a.Of, a.Tries, a.Since = phase, "", "", "", 0, 0, 0, time.Now().UTC()
		return nil
	})
	if err != nil {
		return App{}, err
	}
	if stop {
		m.stopJob(ctx, id)
	}
	return a.Hide(), m.startJob(ctx, a)
}

func (m *Manager) stopJob(ctx context.Context, id string) {
	if _, err := m.Run.Run(ctx, "", "systemctl", "stop", jobUnit(id)); err != nil {
		m.log().Warn("the job does not stop", "app", id, "err", err)
	}
}

// Cancel a job that still fetches: the app stays as it was.
func (m *Manager) Cancel(ctx context.Context, id string) (App, error) {
	var fetched []string
	a, err := m.change(id, func(a *App) error {
		if a.Phase == "" {
			return refuse("no_job", "")
		}
		if a.Step != stepFetch {
			return refuse("busy", a.Phase)
		}
		fetched = a.Fetching
		code := ""
		if !a.HasData {
			code = ErrStopped
		}
		over(a, code, "")
		return nil
	})
	if err != nil {
		return App{}, err
	}
	m.stopJob(ctx, id)
	m.dropImages(ctx, fetched)
	return a.Hide(), nil
}

// Set changes an app: limits, ports, folders, variables, images. Trusted: the
// administrator gave the password, see App.Keep.
func (m *Manager) Set(ctx context.Context, a App, trusted bool) (App, error) {
	return m.begin(ctx, a.ID, PhaseInstalling, func(was *App) error {
		if a.Keep(*was) && !trusted {
			return refuse("password_needed", "")
		}
		a.Catalog, a.Pool, a.Created, a.Autostart, a.Stopped, a.State = was.Catalog, was.Pool, was.Created, was.Autostart, was.Stopped, was.State
		a.Machine, a.HasData, a.LeftOut = was.Machine, was.HasData, nil
		if err := m.check(&a); err != nil {
			return err
		}
		if was.HasData { // until the images are here it can go back to this
			old := *was
			old.State = State{}
			a.Was = &old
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
		a.Erase, a.Stopped, a.Was = erase, true, nil
		return nil
	})
	return err
}

// Power starts or stops an app. Without one of its folders it does not start,
// but the wish is kept: it starts with the computer when the folder is back,
// and until then List says why it does not run.
func (m *Manager) Power(ctx context.Context, id string, on bool) (App, error) {
	var gone error
	a, err := m.change(id, func(a *App) error {
		if a.Phase != "" {
			return refuse("busy", a.Phase)
		}
		if !a.HasData {
			return refuse("not_installed", "")
		}
		if on {
			if err := m.pool(a.Pool); err != nil {
				return err
			}
			switch code, at := m.folderGone(*a); code {
			case "":
			case ErrPoolAway:
				gone = refuse("pool_away", at)
			default:
				gone = &Invalid{Problems: []Problem{{Where: "folders", Code: "folder_gone", Value: at, Fatal: true}}}
			}
			a.Error, a.Detail = "", ""
		}
		a.Stopped = !on
		return nil
	})
	if err != nil {
		return App{}, err
	}
	switch {
	case gone != nil:
		if err := m.enable(ctx, a); err != nil {
			return App{}, err
		}
		return App{}, gone
	case on:
		err = m.up(ctx, a)
	default:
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
	return m.logs(ctx, id, service, n, time.Time{})
}

func (m *Manager) logs(ctx context.Context, id, service string, n int, since time.Time) ([]Line, error) {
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
	if !since.IsZero() {
		args = append(args, fmt.Sprintf("--since=@%d", since.Unix()))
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
		mode := os.FileMode(0o600) // a command may have a password in it
		if filepath.Dir(f.Path) == filepath.Clean(m.Render.Units) {
			mode = 0o644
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

// down stops an app. A job waits for it, and until the job starts the app
// again nothing else does, also not a restart of the computer.
func (m *Manager) down(ctx context.Context, a App, job bool) error {
	if job {
		_, _ = m.Run.Run(ctx, "", "systemctl", "disable", a.Target())
	} else if err := m.enable(ctx, a); err != nil {
		return err
	}
	return m.stop(ctx, a, job)
}

// stop the units that are there: an app that was never installed has none,
// and systemd takes that for a failure.
func (m *Manager) stop(ctx context.Context, a App, wait bool) error {
	names := append([]string{a.Target(), a.foldersUnit()}, m.serviceUnits(a)...)
	text, err := m.Run.Run(ctx, "", "systemctl", append([]string{"show", "--property=Id,LoadState"}, names...)...)
	if err != nil {
		return err
	}
	args := []string{"stop"}
	if !wait {
		args = append(args, "--no-block")
	}
	n := len(args)
	for _, block := range strings.Split(text, "\n\n") {
		id, state := "", ""
		for _, l := range strings.Split(block, "\n") {
			if v, ok := strings.CutPrefix(l, "Id="); ok {
				id = v
			} else if v, ok := strings.CutPrefix(l, "LoadState="); ok {
				state = v
			}
		}
		if id != "" && state != "not-found" {
			args = append(args, id)
		}
	}
	if len(args) == n {
		return nil
	}
	_, err = m.Run.Run(ctx, "", "systemctl", args...)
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
		lines, _ := m.logs(ctx, a.ID, s.Name, 12, a.Since) // not of an app that had this name before
		var b strings.Builder
		fmt.Fprintf(&b, "%s:", s.Name)
		for _, l := range lines {
			b.WriteString("\n" + l.Text)
		}
		if s.Health != nil { // "curl: not found"
			said, _ := m.Run.Run(ctx, "", "podman", "inspect", "--format={{range .State.Health.Log}}{{.Output}}{{end}}", a.container(s.Name))
			if said = strings.TrimSpace(plain(said)); said != "" {
				b.WriteString("\nhealthcheck: " + said)
			}
		}
		out := b.String()
		if len(out) > detailSize {
			out = s.Name + ": …" + strings.ToValidUTF8(out[len(out)-detailSize:], "")
		}
		return out
	}
	return ""
}

// Tidy goes on with jobs that a restart has cut off, and writes units that an
// update of the system renders differently. A return to the system before also
// brings its /etc: apps installed since have no units there, those switched on
// or off since are as they were, and their users may have no numbers.
func (m *Manager) Tidy(ctx context.Context) {
	all := m.All()
	if len(all) > 0 {
		if err := m.ranges(); err != nil {
			m.log().Error("numbers for the users of apps", "err", err)
		}
	}
	for _, a := range all {
		if a.Phase == "" {
			if a.HasData {
				if err := m.restore(ctx, a); err != nil {
					m.log().Error("units of an app", "app", a.ID, "err", err)
				}
			}
			continue
		}
		if !m.working(ctx, a.ID) {
			if err := m.launch(ctx, a); err != nil {
				m.log().Error("a job does not go on", "app", a.ID, "err", err)
			}
		}
	}
	for _, p := range m.Pools() {
		m.tidyPool(ctx, p)
	}
}

// restore the units of an app, and whether it starts with the computer, as the
// record says.
func (m *Manager) restore(ctx context.Context, a App) error {
	stale := m.stale(a)
	if stale {
		if err := m.write(ctx, a); err != nil {
			return err
		}
	}
	out, _ := m.Run.Run(ctx, "", "systemctl", "is-enabled", a.Target()) // "disabled" is a failure for it
	on, want := strings.TrimSpace(out) == "enabled", a.Autostart && !a.Stopped
	switch {
	case want && (stale || !on):
		return m.up(ctx, a)
	case !want && on: // it is on its way up already
		return m.down(ctx, a, false)
	}
	return nil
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
	apps, err := m.appsDir(ctx, pool, false)
	if err != nil {
		return
	}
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
		newer, sure := false, true
		for _, s := range a.Services {
			d, err := m.Registry.Digest(ctx, s.Image)
			if err != nil {
				m.log().Warn("looking for a newer version", "app", a.ID, "err", err)
				sure = false
				continue
			}
			newer = newer || s.Digest != "" && d != s.Digest
		}
		if newer != a.Newer && (newer || sure) {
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
	return m.off(ctx, func(a App) bool { return m.uses(a, pool) })
}

// OffFolder stops the apps that were given dir, a folder inside it or one
// around it: what they write while it is replaced or moved would be lost.
func (m *Manager) OffFolder(ctx context.Context, dir string) (back func(), err error) {
	return m.off(ctx, func(a App) bool {
		return slices.ContainsFunc(a.Folders(), func(f string) bool {
			return strings.HasPrefix(f+"/", dir+"/") || strings.HasPrefix(dir+"/", f+"/")
		})
	})
}

func (m *Manager) off(ctx context.Context, concerned func(App) bool) (back func(), err error) {
	var stopped []App
	back = func() {
		for _, a := range stopped {
			if now, err := m.Load(a.ID); err == nil {
				a = now // its folders may have another path by now
			}
			if a.Stopped || a.Phase != "" {
				continue
			}
			if err := m.up(context.WithoutCancel(ctx), a); err != nil {
				m.log().Error("an app does not start again", "app", a.ID, "err", err)
			}
		}
	}
	all := slices.DeleteFunc(m.All(), func(a App) bool { return !concerned(a) })
	// Before any is stopped: who waits for a busy one asks again and again, and
	// the others would stop and start each time (BUG-929).
	for _, a := range all {
		if a.Phase != "" {
			return func() {}, refuse("app_busy", a.Title)
		}
	}
	for _, a := range all {
		if !a.Stopped {
			stopped = append(stopped, a) // also when it stops only half
		}
		// Not through the record: it is on, and starts when the pool is back.
		if err := m.stop(ctx, a, true); err != nil {
			back()
			return func() {}, err
		}
	}
	return back, nil
}

// PoolBack starts the apps of a pool that was connected. Was is its name
// before, when it comes from this computer.
func (m *Manager) PoolBack(ctx context.Context, pool, was string) {
	if was != "" && was != pool && !m.there(was) {
		m.FolderMoved(ctx, filepath.Join(m.Render.Pools, was), filepath.Join(m.Render.Pools, pool))
	}
	for _, l := range m.Leftovers() {
		if l.Pool != pool || !l.Here {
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
		if m.uses(a, pool) && !a.Stopped && a.Phase == "" && a.HasData {
			if err := m.up(ctx, a); err != nil {
				m.log().Error("an app does not start", "app", a.ID, "err", err)
			}
		}
	}
}

// FolderMoved: what apps were given of the folder old is in the folder now.
func (m *Manager) FolderMoved(ctx context.Context, old, now string) {
	old += "/"
	for _, a := range m.All() {
		if a.Phase != "" || !slices.ContainsFunc(a.Folders(), func(f string) bool { return strings.HasPrefix(f+"/", old) }) {
			continue
		}
		a, err := m.change(a.ID, func(a *App) error {
			for i := range a.Services {
				for j := range a.Services[i].Mounts {
					if rest, ok := strings.CutPrefix(a.Services[i].Mounts[j].Folder+"/", old); ok {
						a.Services[i].Mounts[j].Folder = filepath.Join(now, rest)
					}
				}
			}
			return nil
		})
		if err == nil && a.HasData {
			err = m.write(ctx, a)
		}
		if err != nil {
			m.log().Error("moved folders of an app", "app", a.ID, "err", err)
		}
	}
}
