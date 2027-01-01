// SPDX-License-Identifier: MPL-2.0

// Package apps runs other people's programs on Kinolune OS in containers
// (DIST-050, ADR "Apps of Kinolune OS"). An App is our own record of what
// runs; Quadlet units for Podman are rendered from it (quadlet.go). It comes
// from the catalog or from a person's Compose file (compose.go), and both go
// through Check: what the record cannot say, an app cannot have.
package apps

import (
	"errors"
	"fmt"
	"net"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// App is one app: its containers, its data on a pool and what it may use.
type App struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	// Catalog: the entry it was made from, "" for a person's own.
	Catalog  string    `json:"catalog,omitempty"`
	Pool     string    `json:"pool"`
	Services []Service `json:"services"`
	Web      *Web      `json:"web,omitempty"`
	// Autostart: starts with the computer. Stopped: a person stopped it.
	Autostart bool      `json:"autostart"`
	Stopped   bool      `json:"stopped,omitempty"`
	Created   time.Time `json:"created"`
	State
}

// State is what goes on with an app between two requests.
type State struct {
	// Phase: a job that runs (Phase* constants), "" when none does.
	Phase string `json:"phase,omitempty"`
	// Step of the job that is done, for going on after a power cut.
	Step string `json:"step,omitempty"`
	// Done of Of: images fetched (installing, updating).
	Done int `json:"done,omitempty"`
	Of   int `json:"of,omitempty"`
	// MoveTo: the pool it goes to (moving).
	MoveTo string `json:"move_to,omitempty"`
	// Erase: the data goes too (removing).
	Erase bool `json:"erase,omitempty"`
	// Error: why the last job did not work out (Err* constants); Detail is
	// what the system said.
	Error  string `json:"error,omitempty"`
	Detail string `json:"detail,omitempty"`
	// Before: digests of the images before the last update, by service. The
	// data of that time is in a snapshot, so the update can be undone.
	Before   map[string]string `json:"before,omitempty"`
	BeforeAt time.Time         `json:"before_at,omitzero"`
	// Newer: the registries have newer images.
	Newer bool `json:"newer,omitempty"`
}

// Phases of an app.
const (
	PhaseInstalling = "installing"
	PhaseUpdating   = "updating"
	PhaseUndoing    = "undoing"
	PhaseMoving     = "moving"
	PhaseRemoving   = "removing"
)

// Reasons of a job that failed.
const (
	ErrImage    = "image"     // an image could not be fetched
	ErrNoRoom   = "no_room"   // the system disk or the pool is full
	ErrStart    = "start"     // it does not start
	ErrUndone   = "undone"    // the new version does not start, the old one is back
	ErrPoolAway = "pool_away" // the pool is not there
	ErrFailed   = "failed"
)

// Service is one container.
type Service struct {
	Name  string `json:"name"`
	Image string `json:"image"`
	// Digest: exactly this image runs; set when it was fetched.
	Digest     string   `json:"digest,omitempty"`
	Entrypoint []string `json:"entrypoint,omitempty"`
	Command    []string `json:"command,omitempty"`
	User       string   `json:"user,omitempty"`
	WorkDir    string   `json:"work_dir,omitempty"`
	Env        []Env    `json:"env,omitempty"`
	Ports      []Port   `json:"ports,omitempty"`
	Mounts     []Mount  `json:"mounts,omitempty"`
	Tmpfs      []string `json:"tmpfs,omitempty"`
	// After: services that start first; Healthy: and answer their check.
	After  []Needs `json:"after,omitempty"`
	Health *Health `json:"health,omitempty"`
	// Limits, 0: none.
	Memory int64   `json:"memory,omitempty"`
	CPUs   float64 `json:"cpus,omitempty"`
	Shm    int64   `json:"shm,omitempty"`
	// GPU: may use the video card.
	GPU bool `json:"gpu,omitempty"`
	// StopSeconds it gets to finish, 0: 10.
	StopSeconds int `json:"stop_seconds,omitempty"`
}

// Env is a variable. Secret values are not shown without a password.
type Env struct {
	Name   string `json:"name"`
	Value  string `json:"value"`
	Secret bool   `json:"secret,omitempty"`
}

// Port of the computer that leads into the container.
type Port struct {
	Host      int    `json:"host"`
	Container int    `json:"container"`
	Proto     string `json:"proto,omitempty"` // "" is tcp
}

// Protocol of the port.
func (p Port) Protocol() string {
	if p.Proto == "" {
		return "tcp"
	}
	return p.Proto
}

// Mount is a folder in the container: the app's own data (Data, a name) or
// a folder of people that the app was given (Folder, a path on this
// computer).
type Mount struct {
	Data   string `json:"data,omitempty"`
	Folder string `json:"folder,omitempty"`
	Target string `json:"target"`
	// Write: may change the files. Data is always writable.
	Write bool `json:"write,omitempty"`
}

// Needs is a service that starts earlier.
type Needs struct {
	Name    string `json:"name"`
	Healthy bool   `json:"healthy,omitempty"`
}

// Health is how to see that a container works.
type Health struct {
	// Test: a command, or one string for the shell of the container.
	Test     []string `json:"test"`
	Shell    bool     `json:"shell,omitempty"`
	Interval int      `json:"interval,omitempty"` // seconds
	Timeout  int      `json:"timeout,omitempty"`
	Retries  int      `json:"retries,omitempty"`
	Start    int      `json:"start,omitempty"`
}

// Web is the page of the app.
type Web struct {
	// Port of the computer, one of the ports of the services.
	Port  int    `json:"port"`
	Path  string `json:"path,omitempty"`
	HTTPS bool   `json:"https,omitempty"`
}

// Problem is something wrong in an app, at a field a form can show.
type Problem struct {
	// Where: "title", "pool", "services.web.ports.0", …
	Where string `json:"where"`
	Code  string `json:"code"`
	// Value: what the text is about (a port, a key of Compose).
	Value string `json:"value,omitempty"`
	// Fatal problems stop the installation; others are only told.
	Fatal bool `json:"fatal"`
}

func (p Problem) Error() string { return strings.TrimRight(p.Where+": "+p.Code+" "+p.Value, " ") }

var (
	idRE     = regexp.MustCompile(`^[a-z][a-z0-9]*(-[a-z0-9]+)*$`)
	nameRE   = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)
	envRE    = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_.]{0,127}$`)
	userRE   = regexp.MustCompile(`^[a-z0-9_][a-z0-9_-]{0,31}(:[a-z0-9_][a-z0-9_-]{0,31})?$`)
	digestRE = regexp.MustCompile(`^sha256:[0-9a-f]{64}$`)
	// registry/path:tag; a registry has a dot or a port, as Docker sees it.
	imageRE = regexp.MustCompile(`^([a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?/)?[a-z0-9]+([._-]+[a-z0-9]+)*(/[a-z0-9]+([._-]+[a-z0-9]+)*)*(:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127})?(@sha256:[0-9a-f]{64})?$`)
)

// Limits of one app.
const (
	maxID       = 24
	maxTitle    = 60
	maxServices = 12
	maxPerKind  = 64
	maxValue    = 4096
)

// ValidID checks the id of an app.
func ValidID(id string) bool { return len(id) <= maxID && idRE.MatchString(id) }

// ErrName: no id can be made from a title.
var ErrName = errors.New("no id in this title")

// MakeID is an id for a title that is not taken.
func MakeID(title string, taken func(string) bool) string {
	var b strings.Builder
	dash := false
	for _, r := range strings.ToLower(title) {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' {
			if dash && b.Len() > 0 {
				b.WriteByte('-')
			}
			b.WriteRune(r)
			dash = false
		} else {
			dash = true
		}
	}
	base := b.String()
	if base == "" {
		base = "app"
	} else if base[0] >= '0' && base[0] <= '9' {
		base = "app-" + base
	}
	base = strings.TrimRight(base[:min(len(base), maxID-4)], "-")
	id := base
	for n := 2; taken(id); n++ {
		id = base + "-" + strconv.Itoa(n)
	}
	return id
}

// FullImage is the name with its registry and tag, as Podman wants it:
// short names would be guessed by the configuration of the machine.
func FullImage(image string) string {
	name, digest, _ := strings.Cut(image, "@")
	first, rest, slash := strings.Cut(name, "/")
	if !slash {
		name = "docker.io/library/" + name
	} else if !strings.ContainsAny(first, ".:") && first != "localhost" {
		name = "docker.io/" + name
	} else if first == "docker.io" && !strings.Contains(rest, "/") {
		name = "docker.io/library/" + rest
	}
	if digest != "" {
		return name + "@" + digest
	}
	if !strings.Contains(name[strings.LastIndex(name, "/")+1:], ":") {
		name += ":latest"
	}
	return name
}

// clean: one line without control characters; what goes into a unit or an
// environment file may not begin another line there.
func clean(s string) bool {
	return !strings.ContainsFunc(s, func(r rune) bool { return r < ' ' || r == 0x7f })
}

// containerPath: an absolute path in the container without ":" (it separates
// the parts of a volume) or "," (the options).
func containerPath(p string) bool {
	return strings.HasPrefix(p, "/") && path.Clean(p) == p && p != "/" && clean(p) && !strings.ContainsAny(p, ":,") && len(p) <= 255
}

// FolderRoots are where the folders of people are. "*" is a pool.
// Personal folders and copies are not among them.
type FolderRoots struct {
	Media string // /var/srv/media
	Pools string // /var/srv/pools
}

// Allowed tells whether an app may be given this folder, by its name only:
// whether it is there, and without links, sees Open.
func (r FolderRoots) Allowed(p string) bool {
	if !filepath.IsAbs(p) || filepath.Clean(p) != p || !clean(p) || strings.ContainsAny(p, ":,") {
		return false
	}
	for _, part := range strings.Split(p, "/") {
		if part != "" && part[0] == '.' { // versions, the trash, files on their way
			return false
		}
	}
	if p == r.Media || strings.HasPrefix(p, r.Media+"/") {
		return true
	}
	rest, ok := strings.CutPrefix(p, r.Pools+"/")
	if !ok {
		return false
	}
	parts := strings.Split(rest, "/")
	if len(parts) < 2 {
		return false
	}
	// "shares" itself holds folders with different rights: one at a time.
	return parts[1] == "media" || parts[1] == "photos" || parts[1] == "shares" && len(parts) > 2
}

// ReservedPorts of the system: an app never gets them.
var ReservedPorts = []int{22, 80, 443, 445, 3702, 5353, 5355, 5357, 8487, 9090}

// Check tells everything that is wrong with the record itself. Ports in use
// and the pool are the manager's to see.
func (a App) Check(roots FolderRoots) []Problem {
	var out []Problem
	bad := func(where, code, value string) {
		out = append(out, Problem{Where: where, Code: code, Value: value, Fatal: true})
	}
	if !ValidID(a.ID) {
		bad("id", "id", a.ID)
	}
	if t := strings.TrimSpace(a.Title); t == "" || t != a.Title || len([]rune(t)) > maxTitle || !clean(t) {
		bad("title", "title", "")
	}
	if len(a.Services) == 0 || len(a.Services) > maxServices {
		bad("services", "services", strconv.Itoa(len(a.Services)))
	}
	names := map[string]Service{}
	hosts := map[string]bool{}
	for i, s := range a.Services {
		at := "services." + s.Name
		if !nameRE.MatchString(s.Name) {
			bad(fmt.Sprintf("services.%d.name", i), "name", s.Name)
			continue
		}
		if _, dup := names[s.Name]; dup {
			bad(at, "twice", s.Name)
		}
		names[s.Name] = s
		if len(s.Image) > 255 || !imageRE.MatchString(s.Image) {
			bad(at+".image", "image", s.Image)
		}
		if s.Digest != "" && !digestRE.MatchString(s.Digest) {
			bad(at+".image", "image", s.Digest)
		}
		if s.User != "" && !userRE.MatchString(s.User) {
			bad(at+".user", "user", s.User)
		}
		if s.WorkDir != "" && !containerPath(s.WorkDir) {
			bad(at+".work_dir", "path", s.WorkDir)
		}
		for _, c := range slices.Concat(s.Entrypoint, s.Command) {
			if !clean(c) || len(c) > maxValue {
				bad(at+".command", "command", "")
				break
			}
		}
		seen := map[string]bool{}
		for j, e := range s.Env {
			where := fmt.Sprintf("%s.env.%d", at, j)
			switch {
			case !envRE.MatchString(e.Name):
				bad(where, "env_name", e.Name)
			case seen[e.Name]:
				bad(where, "twice", e.Name)
			case !clean(e.Value) || len(e.Value) > maxValue:
				bad(where, "env_value", e.Name)
			}
			seen[e.Name] = true
		}
		for j, p := range s.Ports {
			where := fmt.Sprintf("%s.ports.%d", at, j)
			key := fmt.Sprintf("%d/%s", p.Host, p.Protocol())
			switch {
			case p.Host < 1 || p.Host > 65535 || p.Container < 1 || p.Container > 65535 || p.Protocol() != "tcp" && p.Protocol() != "udp":
				bad(where, "port", key)
			case slices.Contains(ReservedPorts, p.Host):
				bad(where, "port_system", strconv.Itoa(p.Host))
			case hosts[key]:
				bad(where, "twice", strconv.Itoa(p.Host))
			}
			hosts[key] = true
		}
		targets := map[string]bool{}
		for j, m := range s.Mounts {
			where := fmt.Sprintf("%s.mounts.%d", at, j)
			switch {
			case !containerPath(m.Target):
				bad(where, "path", m.Target)
			case targets[m.Target]:
				bad(where, "twice", m.Target)
			case m.Data != "" && m.Folder != "" || m.Data == "" && m.Folder == "":
				bad(where, "folder_missing", m.Target)
			case m.Data != "" && !nameRE.MatchString(m.Data):
				bad(where, "name", m.Data)
			case m.Folder != "" && !roots.Allowed(m.Folder):
				bad(where, "folder_closed", m.Folder)
			case m.Folder != "" && m.Write && !strings.HasPrefix(m.Folder, roots.Pools+"/"):
				// The system disk is mounted with setuid programs.
				bad(where, "folder_read_only", m.Folder)
			}
			targets[m.Target] = true
		}
		for _, t := range s.Tmpfs {
			if !containerPath(t) {
				bad(at+".tmpfs", "path", t)
			}
		}
		if h := s.Health; h != nil {
			if len(h.Test) == 0 || h.Shell && len(h.Test) != 1 || slices.ContainsFunc(h.Test, func(t string) bool { return !clean(t) || len(t) > maxValue }) ||
				min(h.Interval, h.Timeout, h.Retries, h.Start) < 0 || max(h.Interval, h.Timeout, h.Start) > 3600 || h.Retries > 1000 {
				bad(at+".health", "health", "")
			}
		}
		if s.Memory != 0 && s.Memory < 16<<20 {
			bad(at+".memory", "memory", "")
		}
		if s.CPUs < 0 || s.CPUs > 1024 || s.CPUs != s.CPUs {
			bad(at+".cpus", "cpus", "")
		}
		if s.Shm < 0 || s.Shm > 64<<30 {
			bad(at+".shm", "memory", "")
		}
		if s.StopSeconds < 0 || s.StopSeconds > 600 {
			bad(at+".stop_seconds", "time", "")
		}
		if max(len(s.Env), len(s.Ports), len(s.Mounts), len(s.Tmpfs), len(s.After), len(s.Command), len(s.Entrypoint)) > maxPerKind {
			bad(at, "too_many", "")
		}
	}
	for _, s := range a.Services {
		for _, n := range s.After {
			dep, ok := names[n.Name]
			if !ok {
				bad("services."+s.Name+".after", "no_service", n.Name)
			} else if n.Healthy && dep.Health == nil {
				bad("services."+s.Name+".after", "no_health", n.Name)
			}
		}
	}
	if loop := a.loop(); loop != "" {
		bad("services."+loop+".after", "loop", loop)
	}
	if w := a.Web; w != nil {
		if !hosts[fmt.Sprintf("%d/tcp", w.Port)] {
			bad("web", "port", strconv.Itoa(w.Port))
		}
		if w.Path != "" && (!strings.HasPrefix(w.Path, "/") || strings.HasPrefix(w.Path, "//") || !clean(w.Path) || strings.ContainsAny(w.Path, `"'<>\ `)) {
			bad("web", "path", w.Path)
		}
	}
	return out
}

// loop is a service that waits for itself, or "".
func (a App) loop() string {
	after := map[string][]Needs{}
	for _, s := range a.Services {
		after[s.Name] = s.After
	}
	state := map[string]int{} // 1: on the way, 2: fine
	var visit func(string) bool
	visit = func(n string) bool {
		if state[n] != 0 {
			return state[n] == 1
		}
		state[n] = 1
		for _, x := range after[n] {
			if visit(x.Name) {
				return true
			}
		}
		state[n] = 2
		return false
	}
	for _, s := range a.Services {
		if visit(s.Name) {
			return s.Name
		}
	}
	return ""
}

// Folders of people that the app uses.
func (a App) Folders() []string {
	var out []string
	for _, s := range a.Services {
		for _, m := range s.Mounts {
			if m.Folder != "" && !slices.Contains(out, m.Folder) {
				out = append(out, m.Folder)
			}
		}
	}
	return out
}

// DataDirs are the app's own folders on its pool.
func (a App) DataDirs() []string {
	var out []string
	for _, s := range a.Services {
		for _, m := range s.Mounts {
			if m.Data != "" && !slices.Contains(out, m.Data) {
				out = append(out, m.Data)
			}
		}
	}
	return out
}

// Hide takes the secret values out, for answers to the browser.
func (a App) Hide() App {
	a.Services = slices.Clone(a.Services)
	for i := range a.Services {
		s := &a.Services[i]
		s.Env = slices.Clone(s.Env)
		for j := range s.Env {
			if s.Env[j].Secret {
				s.Env[j].Value = ""
			}
		}
	}
	return a
}

// Keep puts secrets back that came hidden in a change.
func (a *App) Keep(old App) {
	for i := range a.Services {
		s := &a.Services[i]
		k := slices.IndexFunc(old.Services, func(x Service) bool { return x.Name == s.Name })
		if k < 0 {
			continue
		}
		was := old.Services[k]
		if s.Image == was.Image {
			s.Digest = was.Digest
		} else {
			s.Digest = ""
		}
		for j := range s.Env {
			e := &s.Env[j]
			if !e.Secret || e.Value != "" {
				continue
			}
			if n := slices.IndexFunc(was.Env, func(x Env) bool { return x.Name == e.Name && x.Secret }); n >= 0 {
				e.Value = was.Env[n].Value
			}
		}
	}
}

// Address of the page for a person who opened the system at host.
func (w Web) Address(host string) string {
	scheme := "http"
	if w.HTTPS {
		scheme = "https"
	}
	return scheme + "://" + net.JoinHostPort(strings.Trim(host, "[]"), strconv.Itoa(w.Port)) + w.Path
}
