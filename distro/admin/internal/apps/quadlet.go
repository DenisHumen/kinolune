// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// Owners of the files of apps. A process with the number N in a container
// writes as FileOwner+N, never as root or as a person; the group of the
// people who use the shares stays itself. The owners that are on the disk
// already (root and people) are the upper half of the numbers in the
// container: without a number there the kernel refuses to write next to them.
const (
	FileOwner = 1879048192 // 0x70000000, free in the plan of systemd
	ids       = 65536
)

// RenderConfig is where things are and who the people are.
type RenderConfig struct {
	Quadlets  string // /etc/containers/systemd/kinolune
	Units     string // /etc/systemd/system
	State     string // /var/lib/alpha/apps
	Pools     string // /var/srv/pools
	Folders   string // /run/kinolune-apps
	Helper    string // /usr/libexec/alpha/alpha-admin-priv
	LocalTime bool   // the computer has /etc/localtime
	PeopleID  int    // group alpha-users
}

// File to be written.
type File struct {
	Path, Text string
	Secret     bool
}

// Names of the units.
func (a App) unit() string                { return "kinolune-app-" + a.ID }
func (a App) Target() string              { return a.unit() + ".target" }
func (a App) foldersUnit() string         { return a.unit() + "-folders.service" }
func (a App) container(s string) string   { return a.unit() + "." + s }
func (a App) ServiceUnit(s string) string { return a.container(s) + ".service" }

// bridge is the network interface of the app: the firewall knows apps by
// "kapp", and a name has 15 letters at most.
func (a App) bridge() string {
	h := sha256.Sum256([]byte(a.ID))
	return "kapp" + hex.EncodeToString(h[:4])
}

// Dir of the app on its pool.
func (c RenderConfig) Dir(pool, id string) string { return filepath.Join(c.Pools, pool, "apps", id) }

func (c RenderConfig) envFile(id, service string) string {
	return filepath.Join(c.State, id, service+".env")
}

// FolderAt is where the helper opens the n-th folder that an app was given.
func (c RenderConfig) FolderAt(id string, n int) string {
	return filepath.Join(c.Folders, id, strconv.Itoa(n))
}

// DataAt is where the helper opens a folder of the app's own data.
func (c RenderConfig) DataAt(id, name string) string {
	return filepath.Join(c.Folders, id, "data-"+name)
}

// idmap of every mount, see FileOwner. "@": the second number is one in the
// container.
func (c RenderConfig) idmap() string {
	g := c.PeopleID
	return fmt.Sprintf("idmap=uids=@%d-0-%d#@0-%d-%d;gids=@%d-0-%d#@%d-%d-1#@%d-%d-%d#@0-%d-%d#@%d-%d-%d",
		FileOwner, ids, ids, ids,
		FileOwner, g, g, g, FileOwner+g+1, g+1, ids-1-g,
		ids, g, g+1, ids+g+1, ids-1-g)
}

// literal: "%" and "$" mean something in units.
func literal(s string) string {
	return strings.NewReplacer("%", "%%", "$", "$$").Replace(s)
}

// word is one argument of Exec=, in the quotes of systemd.
func word(s string) string {
	return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(literal(s)) + `"`
}

func words(list []string) string {
	out := make([]string, len(list))
	for i, s := range list {
		out[i] = word(s)
	}
	return strings.Join(out, " ")
}

// startSeconds: the longest first start.
const startSeconds = 900

func opened(a App, list []string) []string {
	out := make([]string, len(list))
	for i, s := range list {
		out[i] = a.open(s)
	}
	return out
}

const header = "# SPDX-License-" + "Identifier: MPL-2.0\n# Made by Kinolune OS from the record of the app; changes here are lost.\n"

// Render gives the files of an app. The app was checked.
func (c RenderConfig) Render(a App) []File {
	dir := filepath.Join(c.Quadlets, a.ID)
	title := literal(a.Title)
	folders := a.Folders()
	var out []File

	var b strings.Builder
	fmt.Fprintf(&b, "%s[Unit]\nDescription=Kinolune OS app: %s\nPartOf=%s\n\n[Network]\nNetworkName=%s\nInterfaceName=%s\nDriver=bridge\nIPv6=false\n", header, title, a.Target(), a.unit(), a.bridge())
	out = append(out, File{Path: filepath.Join(dir, a.unit()+".network"), Text: b.String()})

	// The pools first; then the helper looks at them and opens the folders.
	b.Reset()
	where := []string{filepath.Join(c.Pools, a.Pool)}
	for _, f := range folders {
		if rest, ok := strings.CutPrefix(f, c.Pools+"/"); ok {
			pool, _, _ := strings.Cut(rest, "/")
			if p := filepath.Join(c.Pools, pool); !slices.Contains(where, p) {
				where = append(where, p)
			}
		} else if !slices.Contains(where, f) {
			where = append(where, f)
		}
	}
	fmt.Fprintf(&b, "%s[Unit]\nDescription=Kinolune OS app: %s, folders\nPartOf=%s\nAfter=alpha-apps.service\n", header, title, a.Target())
	for _, w := range where {
		fmt.Fprintf(&b, "RequiresMountsFor=%s\n", word(w))
	}
	fmt.Fprintf(&b, "\n[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=%s app-folders %s\nExecStop=%s app-folders-off %s\n", c.Helper, a.ID, c.Helper, a.ID)
	out = append(out, File{Path: filepath.Join(c.Units, a.foldersUnit()), Text: b.String()})

	b.Reset()
	fmt.Fprintf(&b, "%s[Unit]\nDescription=Kinolune OS app: %s\n", header, title)
	for _, s := range a.Services {
		fmt.Fprintf(&b, "Wants=%s\n", a.ServiceUnit(s.Name))
	}
	b.WriteString("After=network-online.target\nWants=network-online.target\n\n[Install]\nWantedBy=multi-user.target\n")
	out = append(out, File{Path: filepath.Join(c.Units, a.Target()), Text: b.String()})

	for _, s := range a.Services {
		out = append(out, File{Path: filepath.Join(dir, a.container(s.Name)+".container"), Text: c.service(a, s, folders)})
		var env strings.Builder
		for _, e := range s.Env {
			fmt.Fprintf(&env, "%s=%s\n", e.Name, e.Value)
		}
		out = append(out, File{Path: c.envFile(a.ID, s.Name), Text: env.String(), Secret: true})
	}
	return out
}

func (c RenderConfig) service(a App, s Service, folders []string) string {
	var b strings.Builder
	p := func(format string, args ...any) { fmt.Fprintf(&b, format+"\n", args...) }
	b.WriteString(header)
	p("[Unit]\nDescription=Kinolune OS app: %s, %s", literal(a.Title), s.Name)
	p("PartOf=%s\nRequires=%s alpha-apps-firewall.service\nAfter=%s alpha-apps-firewall.service", a.Target(), a.foldersUnit(), a.foldersUnit())
	for _, n := range s.After {
		p("Wants=%s\nAfter=%s", a.ServiceUnit(n.Name), a.ServiceUnit(n.Name))
	}
	// It tries again and again, more and more rarely: a database may need
	// an hour after a power cut.
	p("StartLimitIntervalSec=0")

	p("\n[Container]\nContainerName=%s", a.container(s.Name))
	image := FullImage(s.Image)
	if s.Digest != "" {
		image, _, _ = strings.Cut(image, "@")
		// Podman takes a digest without a tag only.
		if i := strings.LastIndex(image, ":"); i > strings.LastIndex(image, "/") {
			image = image[:i]
		}
		image += "@" + s.Digest
	}
	p("Image=%s\nPull=never", image)
	p("UserNS=auto:size=%d\nPodmanArgs=--umask=0002", 2*ids)
	// The name stays from start to start: some databases keep their data
	// under it.
	host := s.Hostname
	if host == "" {
		host = strings.Trim(strings.ReplaceAll(s.Name, "_", "-"), "-")
	}
	p("HostName=%s\nNetwork=%s.network\nNetworkAlias=%s", host, a.unit(), s.Name)
	for _, n := range s.Aliases {
		p("NetworkAlias=%s", n)
	}
	// Podman refuses "local" on a computer whose time zone was never chosen.
	if c.LocalTime && !slices.ContainsFunc(s.Env, func(e Env) bool { return e.Name == "TZ" }) {
		p("Timezone=local")
	}
	p("NoNewPrivileges=true\nSecurityLabelLevel=s0\nLogDriver=journald")
	if s.Init {
		p("RunInit=true")
	}
	p("EnvironmentFile=%s", c.envFile(a.ID, s.Name))
	if len(s.Entrypoint) > 0 {
		e, _ := json.Marshal(opened(a, s.Entrypoint))
		p("Entrypoint=%s", literal(string(e)))
	}
	if len(s.Command) > 0 {
		p("Exec=%s", words(opened(a, s.Command)))
	}
	if s.User != "" {
		u, g, _ := strings.Cut(s.User, ":")
		p("User=%s", u)
		if g != "" {
			p("Group=%s", g)
		}
	}
	if s.WorkDir != "" {
		p("WorkingDir=%s", literal(s.WorkDir))
	}
	for _, x := range s.Ports {
		p("PublishPort=%d:%d/%s", x.Host, x.Container, x.Protocol())
	}
	shared := false
	for _, m := range s.Mounts {
		from, mode := c.DataAt(a.ID, m.Data), "rw"
		if m.Folder != "" {
			shared = true
			from = c.FolderAt(a.ID, slices.Index(folders, m.Folder))
		}
		if m.Folder != "" && !m.Write || m.ReadOnly {
			mode = "ro"
		}
		p("Volume=%s:%s:%s,nosuid,nodev,%s", from, literal(m.Target), mode, c.idmap())
	}
	if shared {
		p("GroupAdd=%d", c.PeopleID)
	}
	for _, t := range s.Tmpfs {
		p("Tmpfs=%s", literal(t))
	}
	if s.GPU {
		p("AddDevice=-/dev/dri")
	}
	if h := s.Health; h != nil {
		kind := "CMD"
		if h.Shell {
			kind = "CMD-SHELL"
		}
		t, _ := json.Marshal(append([]string{kind}, opened(a, h.Test)...))
		p("HealthCmd=%s\nHealthOnFailure=kill", literal(string(t)))
		// Docker only writes down that a container is unhealthy; here it is
		// started again. So the first start, which may fill a database, has all
		// its time; a check that succeeds ends it.
		start := h.Start
		if start == 0 {
			start = startSeconds
		}
		for _, x := range []struct {
			key string
			n   int
		}{{"HealthInterval", h.Interval}, {"HealthTimeout", h.Timeout}, {"HealthStartPeriod", start}} {
			if x.n > 0 {
				p("%s=%ds", x.key, x.n)
			}
		}
		if h.Retries > 0 {
			p("HealthRetries=%d", h.Retries)
		}
		p("Notify=healthy")
	}
	if s.Memory > 0 {
		p("Memory=%d", s.Memory)
	}
	if s.Shm > 0 {
		p("ShmSize=%d", s.Shm)
	}
	if s.CPUs > 0 {
		p("PodmanArgs=--cpus=%s", strconv.FormatFloat(math.Round(s.CPUs*100)/100, 'f', -1, 64))
	}
	stop := s.StopSeconds
	if stop == 0 {
		stop = 10
	}
	p("StopTimeout=%d", stop)

	p("\n[Service]\nRestart=always\nRestartSec=5\nRestartSteps=6\nRestartMaxDelaySec=300")
	// Most programs end with these when they are asked to stop.
	p("SuccessExitStatus=130 137 143")
	// A first start fills a database; the image is there already.
	p("TimeoutStartSec=%d\nTimeoutStopSec=%d", startSeconds, stop+30)
	return b.String()
}
