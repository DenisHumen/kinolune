// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"bytes"
	"errors"
	"fmt"
	"math"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"go.yaml.in/yaml/v3"
)

// Compose reads a Compose file of a person or of the catalog into an App.
// What we do not have, or do not allow, comes back as a Problem at the key it
// was written in: a file that runs differently than its author meant is worse
// than one that does not run.

// maxCompose bytes of a file.
const maxCompose = 128 << 10

// Composed is what a file says.
type Composed struct {
	App      App       `json:"app"`
	Problems []Problem `json:"problems"`
	// Asks: variables without a value; the person fills them in.
	Asks []string `json:"asks,omitempty"`
}

type composer struct {
	out    Composed
	values map[string]string
	pick   func(string) string // a folder of people for ${folder:…}, "" when none
	secret func() string
	made   map[string]string // generated passwords by name
}

func (c *composer) problem(where, code, value string, fatal bool) {
	p := Problem{Where: where, Code: code, Value: value, Fatal: fatal}
	if !slices.Contains(c.out.Problems, p) {
		c.out.Problems = append(c.out.Problems, p)
	}
}

// ParseCompose: values are the variables (.env of Compose).
func ParseCompose(text []byte, values map[string]string) (Composed, error) {
	doc, err := composeDoc(text)
	if err != nil {
		return Composed{}, err
	}
	c := &composer{values: values}
	c.file(doc)
	return c.out, nil
}

// ErrCompose: not a Compose file at all.
var ErrCompose = errors.New("not a compose file")

func composeDoc(text []byte) (*yaml.Node, error) {
	if len(text) > maxCompose {
		return nil, fmt.Errorf("%w: too long", ErrCompose)
	}
	var n yaml.Node
	dec := yaml.NewDecoder(bytes.NewReader(text))
	if err := dec.Decode(&n); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrCompose, err)
	}
	if len(n.Content) != 1 || n.Content[0].Kind != yaml.MappingNode {
		return nil, fmt.Errorf("%w: no keys", ErrCompose)
	}
	// Aliases are written out, with a limit: a small file can unfold into
	// gigabytes.
	left := 20000
	return unfold(n.Content[0], &left, 0)
}

func unfold(n *yaml.Node, left *int, depth int) (*yaml.Node, error) {
	if *left--; *left < 0 || depth > 40 {
		return nil, fmt.Errorf("%w: too many parts", ErrCompose)
	}
	if n.Kind == yaml.AliasNode {
		return unfold(n.Alias, left, depth+1)
	}
	out := *n
	out.Content = nil
	for i := 0; i < len(n.Content); i++ {
		if n.Kind == yaml.MappingNode && i%2 == 0 && n.Content[i].Tag == "!!merge" {
			from, err := unfold(n.Content[i+1], left, depth+1)
			if err != nil {
				return nil, err
			}
			maps := []*yaml.Node{from}
			if from.Kind == yaml.SequenceNode {
				maps = from.Content
			}
			for _, m := range maps {
				if m.Kind != yaml.MappingNode {
					return nil, fmt.Errorf("%w: line %d", ErrCompose, n.Content[i].Line)
				}
				for k := 0; k+1 < len(m.Content); k += 2 {
					if get(n, m.Content[k].Value) == nil && get(&out, m.Content[k].Value) == nil {
						out.Content = append(out.Content, m.Content[k], m.Content[k+1])
					}
				}
			}
			i++
			continue
		}
		x, err := unfold(n.Content[i], left, depth+1)
		if err != nil {
			return nil, err
		}
		out.Content = append(out.Content, x)
	}
	return &out, nil
}

func get(n *yaml.Node, key string) *yaml.Node {
	if n == nil || n.Kind != yaml.MappingNode {
		return nil
	}
	for i := 0; i+1 < len(n.Content); i += 2 {
		if n.Content[i].Value == key {
			return n.Content[i+1]
		}
	}
	return nil
}

func each(n *yaml.Node, f func(key string, v *yaml.Node)) {
	if n == nil || n.Kind != yaml.MappingNode {
		return
	}
	for i := 0; i+1 < len(n.Content); i += 2 {
		f(n.Content[i].Value, n.Content[i+1])
	}
}

func (c *composer) file(doc *yaml.Node) {
	each(doc, func(k string, v *yaml.Node) {
		switch {
		case k == "services" || k == "version" || strings.HasPrefix(k, "x-"):
		case k == "name":
			c.out.App.Title = c.text("name", v)
		case k == "volumes": // ours are folders, whatever they are called
			each(v, func(name string, x *yaml.Node) {
				if d := get(x, "driver_opts"); d != nil {
					c.problem("volumes."+name, "unsupported", "driver_opts", true)
				}
			})
		case k == "networks":
			c.problem("networks", "one_network", "", false)
		default:
			c.problem(k, "unsupported", k, true)
		}
	})
	services := get(doc, "services")
	if services == nil || services.Kind != yaml.MappingNode || len(services.Content) == 0 {
		c.problem("services", "services", "", true)
		return
	}
	each(services, func(name string, v *yaml.Node) { c.service(name, v) })
	c.start(services)
}

// start order needs all services.
func (c *composer) start(services *yaml.Node) {
	for i := range c.out.App.Services {
		s := &c.out.App.Services[i]
		dep := get(get(services, s.Name), "depends_on")
		if dep == nil {
			continue
		}
		if dep.Kind == yaml.MappingNode {
			each(dep, func(n string, v *yaml.Node) {
				need := Needs{Name: n}
				switch cond := get(v, "condition"); {
				case cond == nil || cond.Value == "service_started":
				case cond.Value == "service_healthy":
					need.Healthy = true
				default:
					c.problem("services."+s.Name+".depends_on", "unsupported", cond.Value, true)
				}
				if r := get(v, "required"); r != nil && r.Value == "false" && get(services, n) == nil {
					return
				}
				s.After = append(s.After, need)
			})
			continue
		}
		for _, n := range c.list("services."+s.Name+".depends_on", dep) {
			s.After = append(s.After, Needs{Name: n})
		}
	}
}

// Keys that change nothing here.
var ignored = []string{"restart", "container_name", "hostname", "labels", "logging", "pull_policy", "stdin_open", "tty", "expose", "init", "annotations", "attach", "profiles", "platform", "stop_signal", "domainname", "mac_address"}

// Keys that reach for the computer itself: the text says why not.
var refused = []string{"privileged", "network_mode", "pid", "ipc", "uts", "userns_mode", "cgroup", "cgroup_parent", "cap_add", "security_opt", "device_cgroup_rules", "volumes_from", "sysctls", "runtime", "gpus"}

func (c *composer) service(name string, n *yaml.Node) {
	at := "services." + name
	s := Service{Name: name}
	if n.Kind != yaml.MappingNode {
		c.problem(at, "unsupported", name, true)
		return
	}
	each(n, func(k string, v *yaml.Node) {
		where := at + "." + k
		switch k {
		case "image":
			s.Image = c.text(where, v)
		case "command":
			s.Command = c.command(where, v)
		case "entrypoint":
			s.Entrypoint = c.command(where, v)
		case "user":
			s.User = c.text(where, v)
		case "working_dir":
			s.WorkDir = c.text(where, v)
		case "environment":
			c.environment(where, v, &s)
		case "env_file":
			c.problem(where, "env_file", c.text(where, scalar(v)), true)
		case "ports":
			c.ports(where, v, &s)
		case "volumes":
			c.volumes(where, v, &s)
		case "tmpfs":
			for _, t := range c.list(where, v) {
				t, _, _ = strings.Cut(t, ":")
				s.Tmpfs = append(s.Tmpfs, t)
			}
		case "healthcheck":
			s.Health = c.health(where, v)
		case "depends_on": // in start
		case "mem_limit":
			s.Memory = c.size(where, v)
		case "shm_size":
			s.Shm = c.size(where, v)
		case "cpus":
			s.CPUs = c.number(where, v)
		case "deploy":
			c.deploy(where, v, &s)
		case "devices":
			for _, d := range c.list(where, v) {
				d, _, _ = strings.Cut(d, ":")
				if d == "/dev/dri" || strings.HasPrefix(d, "/dev/dri/") {
					s.GPU = true
				} else {
					c.problem(where, "device", d, true)
				}
			}
		case "stop_grace_period":
			s.StopSeconds = c.seconds(where, v)
		case "networks":
			c.problem("networks", "one_network", "", false)
		case "group_add", "cap_drop", "read_only", "ulimits", "extra_hosts", "dns", "oom_score_adj", "mem_reservation", "memswap_limit", "pids_limit":
			c.problem(where, "left_out", k, false)
		case "privileged", "init":
			if k == "privileged" && v.Value != "false" {
				c.problem(where, "refused", k, true)
			}
		case "security_opt":
			for _, o := range c.list(where, v) {
				if !strings.HasPrefix(o, "no-new-privileges") {
					c.problem(where, "refused", o, true)
				}
			}
		default:
			switch {
			case slices.Contains(ignored, k) || strings.HasPrefix(k, "x-"):
			case slices.Contains(refused, k):
				c.problem(where, "refused", strings.TrimSpace(k+" "+scalar(v).Value), true)
			case k == "build":
				c.problem(where, "build", "", true)
			default:
				c.problem(where, "unsupported", k, true)
			}
		}
	})
	if s.Image == "" && get(n, "build") == nil {
		c.problem(at+".image", "image", "", true)
	}
	c.out.App.Services = append(c.out.App.Services, s)
}

// scalar of a node, or an empty one.
func scalar(n *yaml.Node) *yaml.Node {
	for n != nil && n.Kind == yaml.SequenceNode && len(n.Content) > 0 {
		n = n.Content[0]
	}
	if n == nil || n.Kind != yaml.ScalarNode {
		return &yaml.Node{Kind: yaml.ScalarNode}
	}
	return n
}

func (c *composer) text(where string, n *yaml.Node) string {
	if n == nil || n.Kind != yaml.ScalarNode {
		c.problem(where, "value", "", true)
		return ""
	}
	if n.Tag == "!!null" {
		return ""
	}
	return c.fill(where, n.Value)
}

func (c *composer) list(where string, n *yaml.Node) []string {
	if n.Kind == yaml.ScalarNode {
		if n.Tag == "!!null" {
			return nil
		}
		return []string{c.text(where, n)}
	}
	if n.Kind != yaml.SequenceNode {
		c.problem(where, "value", "", true)
		return nil
	}
	var out []string
	for _, x := range n.Content {
		out = append(out, c.text(where, x))
	}
	return out
}

// variable: $NAME, ${NAME}, ${NAME:-default}, ${NAME-default}, ${NAME:?text}.
var variable = regexp.MustCompile(`\$(?:\$|([A-Za-z_][A-Za-z0-9_]*)|\{([^{}]*)\})`)

func (c *composer) fill(where, s string) string {
	return variable.ReplaceAllStringFunc(s, func(m string) string {
		if m == "$$" {
			return "$"
		}
		name := strings.Trim(m[1:], "{}")
		if kind, arg, ok := strings.Cut(name, ":"); ok && c.secret != nil {
			switch kind { // of the catalog only
			case "password":
				if c.made[arg] == "" {
					c.made[arg] = c.secret()
				}
				return c.made[arg]
			case "folder":
				return c.pick(arg)
			}
		}
		def, has, empty := "", false, false
		if i := strings.IndexAny(name, ":-?+"); i >= 0 {
			op := name[i:]
			name = name[:i]
			if strings.HasPrefix(op, ":") {
				empty, op = true, op[1:]
			}
			switch {
			case strings.HasPrefix(op, "-"):
				def, has = op[1:], true
			case strings.HasPrefix(op, "?"):
			default:
				c.problem(where, "variable", m, true)
				return ""
			}
		}
		if v, ok := c.values[name]; ok && (v != "" || !empty) {
			return v
		}
		if has {
			return def
		}
		if !slices.Contains(c.out.Asks, name) {
			c.out.Asks = append(c.out.Asks, name)
		}
		c.problem(where, "variable", name, true)
		return ""
	})
}

func (c *composer) command(where string, n *yaml.Node) []string {
	if n.Kind == yaml.SequenceNode {
		return c.list(where, n)
	}
	out, ok := split(c.text(where, n))
	if !ok {
		c.problem(where, "command", n.Value, true)
	}
	return out
}

// split a command as a shell does, without running anything in it.
func split(s string) ([]string, bool) {
	var out []string
	var b strings.Builder
	var quote rune
	in, esc := false, false
	for _, r := range s {
		switch {
		case esc:
			if quote == '"' && !strings.ContainsRune("\"\\$`\n", r) {
				b.WriteByte('\\')
			}
			b.WriteRune(r)
			esc = false
		case r == '\\' && quote != '\'':
			esc, in = true, true
		case quote != 0:
			if r == quote {
				quote = 0
			} else {
				b.WriteRune(r)
			}
		case r == '\'' || r == '"':
			quote, in = r, true
		case r == ' ' || r == '\t' || r == '\n':
			if in {
				out = append(out, b.String())
				b.Reset()
				in = false
			}
		default:
			b.WriteRune(r)
			in = true
		}
	}
	if in {
		out = append(out, b.String())
	}
	return out, quote == 0 && !esc
}

// secretName: what looks like a password is not shown to everybody who looks
// over the shoulder.
var secretName = regexp.MustCompile(`(?i)(pass|secret|token|key|credential|salt)`)

func (c *composer) environment(where string, n *yaml.Node, s *Service) {
	add := func(name string, v string) {
		s.Env = append(s.Env, Env{Name: name, Value: v, Secret: secretName.MatchString(name) && v != ""})
	}
	if n.Kind == yaml.MappingNode {
		each(n, func(k string, v *yaml.Node) {
			if v.Tag == "!!null" { // the value of the shell it was started in
				add(k, c.fill(where, "${"+k+"}"))
				return
			}
			add(k, c.text(where+"."+k, v))
		})
		return
	}
	if n.Kind != yaml.SequenceNode {
		c.list(where, n)
		return
	}
	for _, x := range n.Content {
		k, v, ok := strings.Cut(x.Value, "=")
		if !ok {
			add(k, c.fill(where, "${"+k+"}"))
			continue
		}
		add(k, c.fill(where+"."+k, v))
	}
}

const maxRange = 20 // ports of one line

func (c *composer) ports(where string, n *yaml.Node, s *Service) {
	if n.Kind != yaml.SequenceNode {
		c.problem(where, "value", "", true)
		return
	}
	for _, x := range n.Content {
		var host, container, proto string
		if x.Kind == yaml.MappingNode {
			container = c.text(where, orEmpty(get(x, "target")))
			host = c.text(where, orEmpty(get(x, "published")))
			proto = c.text(where, orEmpty(get(x, "protocol")))
		} else {
			line := c.text(where, x)
			line, proto, _ = strings.Cut(line, "/")
			parts := strings.Split(line, ":")
			container = parts[len(parts)-1]
			if len(parts) > 1 {
				host = parts[len(parts)-2]
			}
			if len(parts) > 2 && (parts[0] == "127.0.0.1" || parts[0] == "localhost") {
				// Only for the computer itself: nobody would reach it.
				c.problem(where, "port_local", line, false)
				continue
			}
			if len(parts) > 3 {
				c.problem(where, "port", line, true)
				continue
			}
		}
		if proto == "tcp" {
			proto = ""
		}
		c1, c2, ok := portRange(container)
		h1, h2, okHost := portRange(host)
		if host == "" {
			h1, h2, okHost = c1, c2, true
		}
		if !ok || !okHost || c2-c1 != h2-h1 || c2-c1 >= maxRange {
			c.problem(where, "port", strings.Trim(host+":"+container, ":"), true)
			continue
		}
		for i := range c2 - c1 + 1 {
			s.Ports = append(s.Ports, Port{Host: h1 + i, Container: c1 + i, Proto: proto})
		}
	}
}

func orEmpty(n *yaml.Node) *yaml.Node {
	if n == nil {
		return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!null"}
	}
	return n
}

func portRange(s string) (from, to int, ok bool) {
	a, b, two := strings.Cut(s, "-")
	from, err := strconv.Atoi(a)
	if err != nil {
		return 0, 0, false
	}
	to = from
	if two {
		if to, err = strconv.Atoi(b); err != nil {
			return 0, 0, false
		}
	}
	return from, to, from > 0 && to >= from && to <= 65535
}

func (c *composer) volumes(where string, n *yaml.Node, s *Service) {
	if n.Kind != yaml.SequenceNode {
		c.problem(where, "value", "", true)
		return
	}
	for _, x := range n.Content {
		var from, to, opts string
		if x.Kind == yaml.MappingNode {
			from, to = c.text(where, orEmpty(get(x, "source"))), c.text(where, orEmpty(get(x, "target")))
			if get(x, "type") != nil && get(x, "type").Value == "tmpfs" {
				s.Tmpfs = append(s.Tmpfs, to)
				continue
			}
			if r := get(x, "read_only"); r != nil && r.Value == "true" {
				opts = "ro"
			}
		} else {
			line := c.text(where, x)
			parts := strings.Split(line, ":")
			switch len(parts) {
			case 1:
				to = parts[0]
			case 2:
				from, to = parts[0], parts[1]
			case 3:
				from, to, opts = parts[0], parts[1], parts[2]
			default:
				c.problem(where, "value", line, true)
				continue
			}
		}
		if from == noFolder && c.pick != nil {
			continue
		}
		to = path.Clean(to)
		m := Mount{Target: to, Write: !slices.Contains(strings.Split(opts, ","), "ro")}
		switch {
		case strings.Contains(from, "docker.sock") || strings.Contains(from, "podman.sock"):
			c.problem(where, "refused", from, true)
			continue
		case from == "/etc/localtime" || from == "/etc/timezone":
			continue // the time zone comes with TZ
		case strings.HasPrefix(from, "/var/srv/"):
			m.Folder = path.Clean(from)
		case strings.HasPrefix(from, "/") || strings.HasPrefix(from, "~"):
			// A folder of the computer the file was written for: the person
			// points at theirs.
			c.problem(fmt.Sprintf("%s.%d", where, len(s.Mounts)), "folder_pick", from, true)
		default:
			name := from
			if name == "" {
				name = to
			}
			m.Data, m.Write = dataName(name), true
		}
		s.Mounts = append(s.Mounts, m)
	}
}

// dataName of "./data/db", "../x", "pg_data" or "/var/lib/x".
func dataName(s string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(strings.TrimLeft(path.Clean(s), "./")) {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '_' {
			b.WriteRune(r)
		} else if b.Len() > 0 {
			b.WriteByte('-')
		}
	}
	out := strings.Trim(b.String(), "-_")
	if len(out) > 32 {
		out = strings.Trim(out[len(out)-32:], "-_")
	}
	if out == "" {
		return "data"
	}
	return out
}

func (c *composer) health(where string, n *yaml.Node) *Health {
	h := &Health{}
	off := false
	each(n, func(k string, v *yaml.Node) {
		switch k {
		case "test":
			if v.Kind == yaml.ScalarNode {
				h.Test, h.Shell = []string{c.text(where, v)}, true
				return
			}
			t := c.list(where, v)
			switch {
			case len(t) > 0 && t[0] == "NONE":
				off = true
			case len(t) == 2 && t[0] == "CMD-SHELL":
				h.Test, h.Shell = t[1:], true
			case len(t) > 1 && t[0] == "CMD":
				h.Test = t[1:]
			default:
				c.problem(where, "health", "", true)
			}
		case "interval":
			h.Interval = c.seconds(where, v)
		case "timeout":
			h.Timeout = c.seconds(where, v)
		case "start_period":
			h.Start = c.seconds(where, v)
		case "retries":
			h.Retries = int(c.number(where, v))
		case "disable":
			off = off || v.Value == "true"
		case "start_interval":
		default:
			c.problem(where+"."+k, "unsupported", k, true)
		}
	})
	if off || len(h.Test) == 0 {
		return nil // the one of the image, if it has any
	}
	return h
}

func (c *composer) deploy(where string, n *yaml.Node, s *Service) {
	if lim := get(get(n, "resources"), "limits"); lim != nil {
		if m := get(lim, "memory"); m != nil {
			s.Memory = c.size(where, m)
		}
		if p := get(lim, "cpus"); p != nil {
			s.CPUs = c.number(where, p)
		}
	}
	if d := get(get(get(n, "resources"), "reservations"), "devices"); d != nil {
		c.problem(where, "refused", "devices", true)
	}
	if r := get(n, "replicas"); r != nil && r.Value != "1" {
		c.problem(where, "unsupported", "replicas", true)
	}
}

func (c *composer) number(where string, n *yaml.Node) float64 {
	t := c.text(where, n)
	v, err := strconv.ParseFloat(t, 64)
	if err != nil || math.IsNaN(v) || math.IsInf(v, 0) || v < 0 || v > 1e6 {
		c.problem(where, "value", t, true)
		return 0
	}
	return v
}

var sizeRE = regexp.MustCompile(`^([0-9]+(?:\.[0-9]+)?)\s*([bkmgt]?)i?b?$`)

func (c *composer) size(where string, n *yaml.Node) int64 {
	t := strings.ToLower(c.text(where, n))
	m := sizeRE.FindStringSubmatch(t)
	if m == nil {
		c.problem(where, "value", t, true)
		return 0
	}
	v, _ := strconv.ParseFloat(m[1], 64)
	v *= math.Pow(1024, float64(strings.Index("bkmgt", m[2])*min(1, len(m[2]))))
	if v > 1<<50 {
		c.problem(where, "value", t, true)
		return 0
	}
	return int64(v)
}

func (c *composer) seconds(where string, n *yaml.Node) int {
	t := c.text(where, n)
	if v, err := strconv.Atoi(t); err == nil && v >= 0 && v <= 86400 {
		return v
	}
	d, err := time.ParseDuration(t)
	if err != nil || d < 0 || d > 24*time.Hour {
		c.problem(where, "value", t, true)
		return 0
	}
	return max(int(math.Ceil(d.Seconds())), 1)
}
