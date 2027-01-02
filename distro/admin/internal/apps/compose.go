// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"bytes"
	"errors"
	"fmt"
	"math"
	"net"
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
	// data: the name of every volume that was met, by where it comes from.
	data map[string]string
	// inline: a command is read; passwords in it become placeholders.
	inline bool
	// leaked: the text just filled in has a password in it.
	leaked  bool
	skipped map[string]bool // services behind a profile
}

func (c *composer) problem(where, code, value string, fatal bool) {
	p := Problem{Where: where, Code: code, Value: value, Fatal: fatal}
	if !slices.Contains(c.out.Problems, p) {
		c.out.Problems = append(c.out.Problems, p)
	}
}

// ParseCompose: values are the variables (.env of Compose).
func ParseCompose(text []byte, values map[string]string) (Composed, error) {
	c, err := parseCompose(text, values)
	if err != nil {
		return Composed{}, err
	}
	return c.out, nil
}

// Advice is what Check would say about a file that was just read, so that a
// person sees it while writing. The folders of a pool are also seen inside the
// media folder: which of them may be written to, only the manager knows.
func (c Composed) Advice(roots FolderRoots) []Problem {
	a := c.App
	a.ID, a.Title = "app", "app"
	return slices.DeleteFunc(a.Check(roots), func(p Problem) bool {
		return slices.Contains(c.Problems, p) || p.Code == "folder_read_only" && p.Value != roots.Media
	})
}

func parseCompose(text []byte, values map[string]string) (*composer, error) {
	doc, err := composeDoc(text)
	if err != nil {
		return nil, err
	}
	c := &composer{values: values}
	c.file(doc)
	return c, nil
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
				if e := get(x, "external"); e != nil && (e.Kind != yaml.ScalarNode || c.boolean("volumes."+name, e)) {
					c.problem("volumes."+name, "external", name, false)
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
	if len(c.out.App.Services) == 0 {
		c.problem("services", "services", "", true)
	}
	c.start(services)
	c.spread()
}

// spread: a variable with a password of another variable in it is secret too.
func (c *composer) spread() {
	var known []string
	all := c.out.App.Services
	for _, s := range all {
		for _, e := range s.Env {
			if e.Secret && len(e.Value) >= 6 {
				known = append(known, e.Value)
			}
		}
	}
	for i := range all {
		for j := range all[i].Env {
			e := &all[i].Env[j]
			e.Secret = e.Secret || slices.ContainsFunc(known, func(k string) bool { return strings.Contains(e.Value, k) })
		}
	}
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
				if get(services, n) == nil || c.skipped[n] {
					if r := get(v, "required"); r != nil && !c.boolean("services."+s.Name+".depends_on", r) {
						return
					}
					c.problem("services."+s.Name+".depends_on", "no_service", n, true)
				}
				s.After = append(s.After, need)
			})
			continue
		}
		for _, n := range c.list("services."+s.Name+".depends_on", dep) {
			if get(services, n) == nil || c.skipped[n] {
				c.problem("services."+s.Name+".depends_on", "no_service", n, true)
			}
			s.After = append(s.After, Needs{Name: n})
		}
	}
}

// Keys that change nothing here.
var ignored = []string{"labels", "logging", "pull_policy", "stdin_open", "tty", "expose", "annotations", "attach", "platform", "stop_signal", "domainname", "mac_address"}

// Keys that reach for the computer itself: the text says why not.
var refused = []string{"privileged", "network_mode", "pid", "ipc", "uts", "userns_mode", "cgroup", "cgroup_parent", "cap_add", "security_opt", "device_cgroup_rules", "volumes_from", "sysctls", "runtime", "gpus"}

func (c *composer) service(name string, n *yaml.Node) {
	at := "services." + name
	s := Service{Name: name}
	if n.Kind != yaml.MappingNode {
		c.problem(at, "unsupported", name, true)
		return
	}
	// A tool for special cases: Compose does not start it by itself either.
	if p := get(n, "profiles"); p != nil && len(c.list(at+".profiles", p)) > 0 {
		c.problem(at, "profile", name, false)
		if c.skipped == nil {
			c.skipped = map[string]bool{}
		}
		c.skipped[name] = true
		return
	}
	each(n, func(k string, v *yaml.Node) {
		where := at + "." + k
		switch k {
		case "restart":
			c.restart(where, c.text(where, v))
		case "hostname":
			s.Hostname = c.text(where, v)
		case "container_name":
			s.alias(c.text(where, v))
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
				s.Tmpfs = append(s.Tmpfs, c.tmpfs(where, t))
			}
		case "healthcheck":
			s.Health = c.health(where, v)
		case "depends_on": // in start
		case "mem_limit":
			s.Memory = c.size(where, v)
		case "init":
			s.Init = c.boolean(where, v)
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
			each(v, func(_ string, net *yaml.Node) {
				if l := get(net, "aliases"); l != nil {
					for _, n := range c.list(where, l) {
						s.alias(n)
					}
				}
			})
		case "group_add", "cap_drop", "read_only", "ulimits", "extra_hosts", "dns", "oom_score_adj", "mem_reservation", "memswap_limit", "pids_limit":
			c.problem(where, "left_out", k, false)
		case "privileged":
			if c.boolean(where, v) {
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
				what := scalar(v).Value
				if v.Kind == yaml.SequenceNode {
					what = strings.Join(c.list(where, v), ", ") // all at once, not one after another
				}
				c.problem(where, "refused", strings.TrimSpace(k+" "+what), true)
			case k == "build":
				c.problem(where, "build", "", true)
			default:
				c.problem(where, "unsupported", k, true)
			}
		}
	})
	// An empty entrypoint takes away the one of the image: the command runs
	// by itself.
	if e := get(n, "entrypoint"); e != nil && e.Tag != "!!null" && len(s.Entrypoint) == 0 {
		if len(s.Command) > 0 {
			s.Entrypoint, s.Command = s.Command[:1:1], s.Command[1:]
		} else {
			c.problem(at+".entrypoint", "command", "", true)
		}
	}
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

var variable = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*`)

// fill in $NAME, ${NAME}, ${NAME:-default}, ${NAME-default}, ${NAME:?text},
// ${NAME:+other}; a default may have variables of its own.
func (c *composer) fill(where, s string) string { return c.expand(where, s, 0) }

func (c *composer) expand(where, s string, depth int) string {
	var b strings.Builder
	for {
		i := strings.IndexByte(s, '$')
		if i < 0 || i+1 == len(s) {
			b.WriteString(s)
			return b.String()
		}
		b.WriteString(s[:i])
		s = s[i+1:]
		switch {
		case s[0] == '$':
			b.WriteByte('$')
			s = s[1:]
		case s[0] == '{':
			end := closing(s)
			if end < 0 || depth > 8 {
				c.problem(where, "variable", "$"+s, true)
				return b.String()
			}
			b.WriteString(c.value(where, s[1:end], depth))
			s = s[end+1:]
		default:
			name := variable.FindString(s)
			if name == "" {
				b.WriteByte('$')
				continue
			}
			b.WriteString(c.value(where, name, depth))
			s = s[len(name):]
		}
	}
}

// closing brace of the one that s begins with, -1: none.
func closing(s string) int {
	open := 0
	for i := range len(s) {
		switch s[i] {
		case '{':
			open++
		case '}':
			if open--; open == 0 {
				return i
			}
		}
	}
	return -1
}

// value of what stands in the braces.
func (c *composer) value(where, in string, depth int) string {
	if kind, arg, ok := strings.Cut(in, ":"); ok && c.secret != nil {
		switch kind { // of the catalog only
		case "password":
			if c.made[arg] == "" {
				c.made[arg] = c.secret()
			}
			return c.seen("password_"+arg, c.made[arg])
		case "folder":
			return c.pick(arg)
		case "port":
			return arg
		}
	}
	name := variable.FindString(in)
	op, empty := strings.CutPrefix(in[len(name):], ":")
	if name == "" || (op != "" || empty) && !strings.ContainsAny(op[:min(len(op), 1)], "-?+") || empty && op == "" {
		c.problem(where, "variable", "${"+in+"}", true)
		return ""
	}
	v, set := c.values[name]
	set = set && (v != "" || !empty)
	switch {
	case strings.HasPrefix(op, "+"):
		if set {
			return c.expand(where, op[1:], depth+1)
		}
		return ""
	case set:
		return c.seen(name, v)
	case strings.HasPrefix(op, "-"):
		return c.seen(name, c.expand(where, op[1:], depth+1))
	}
	if !slices.Contains(c.out.Asks, name) {
		c.out.Asks = append(c.out.Asks, name)
	}
	c.problem(where, "variable", name, true)
	return ""
}

// seen: the value of a variable goes into the app. A password in a command
// is kept apart from it.
func (c *composer) seen(name, v string) string {
	if !looksSecret(name, v) {
		return v
	}
	c.leaked = true
	if !c.inline {
		return v
	}
	a := &c.out.App
	if !slices.ContainsFunc(a.Secrets, func(e Env) bool { return e.Name == name }) {
		a.Secrets = append(a.Secrets, Env{Name: name, Value: a.open(v), Secret: true})
	}
	return placeholder(name)
}

func (c *composer) command(where string, n *yaml.Node) []string {
	c.inline = true
	defer func() { c.inline = false }()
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
var secretName = regexp.MustCompile(`(?i)(pass|pwd|secret|token|key|credential|salt|dsn|auth)`)

// secretURL: an address with a password in it.
var secretURL = regexp.MustCompile(`://[^/\s:@]*:[^/\s@]+@`)

func looksSecret(name, value string) bool {
	switch strings.ToLower(value) {
	case "", "true", "false", "yes", "no", "on", "off":
		return false // AUTH_ENABLED
	}
	return secretName.MatchString(name) || secretURL.MatchString(value)
}

func (c *composer) environment(where string, n *yaml.Node, s *Service) {
	add := func(name, where, text string) {
		c.leaked = false
		e := Env{Name: name, Value: c.fill(where, text)}
		e.Secret = looksSecret(name, e.Value) || c.leaked && e.Value != ""
		if m := onlyPort.FindStringSubmatch(text); m != nil && c.secret != nil {
			e.PortOf, e.Secret = m[1], false
		}
		s.Env = append(s.Env, e)
	}
	if n.Kind == yaml.MappingNode {
		each(n, func(k string, v *yaml.Node) {
			if v.Value == keptSecret {
				s.Env = append(s.Env, Env{Name: k, Secret: true})
				return
			}
			if v.Tag == "!!null" { // the value of the shell it was started in
				add(k, where, "${"+k+"}")
				return
			}
			if v.Kind != yaml.ScalarNode {
				c.problem(where+"."+k, "value", "", true)
				return
			}
			add(k, where+"."+k, v.Value)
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
			add(k, where, "${"+k+"}")
			continue
		}
		if v == keptSecret {
			s.Env = append(s.Env, Env{Name: k, Secret: true})
			continue
		}
		add(k, where+"."+k, v)
	}
}

const maxRange = 20 // ports of one line

// ${port:8090} of the catalog: the port of the computer, 8090 unless it was
// taken. "${port:8090}:${port:8090}" listens on the same number inside.
var (
	onlyPort  = regexp.MustCompile(`^\$\{port:([0-9]+)\}$`)
	namedPort = regexp.MustCompile(`^\$\{port:([0-9]+)\}:(?:(\$\{port:[0-9]+\})|[0-9]+)(?:/(?:tcp|udp))?$`)
)

func (c *composer) ports(where string, n *yaml.Node, s *Service) {
	if n.Kind != yaml.SequenceNode {
		c.problem(where, "value", "", true)
		return
	}
	for _, x := range n.Content {
		var host, container, proto, address string
		if x.Kind == yaml.MappingNode {
			container = c.text(where, orEmpty(get(x, "target")))
			host = c.text(where, orEmpty(get(x, "published")))
			proto = c.text(where, orEmpty(get(x, "protocol")))
			address = c.text(where, orEmpty(get(x, "host_ip")))
		} else {
			line := c.text(where, x)
			line, proto, _ = strings.Cut(line, "/")
			if strings.HasPrefix(line, "[") {
				address, line, _ = strings.Cut(line[1:], "]:")
			}
			parts := strings.Split(line, ":")
			container = parts[len(parts)-1]
			if len(parts) > 1 {
				host = parts[len(parts)-2]
			}
			if len(parts) > 3 || len(parts) == 3 && address != "" {
				c.problem(where, "port", line, true)
				continue
			}
			if len(parts) == 3 {
				address = parts[0]
			}
		}
		switch ip := net.ParseIP(address); {
		case address == "" || address == "0.0.0.0" || address == "::":
		case address == "localhost" || ip != nil && ip.IsLoopback():
			// Only for the computer itself: nobody would reach it.
			c.problem(where, "port_local", strings.Trim(host+":"+container, ":"), false)
			continue
		default: // here a port is open to the home network, not to one address
			c.problem(where, "port_address", address, false)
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
			p := Port{Host: h1 + i, Container: c1 + i, Proto: proto}
			if m := namedPort.FindStringSubmatch(x.Value); m != nil && c.secret != nil {
				p.Name, p.Inside = m[1], m[2] != ""
			}
			s.Ports = append(s.Ports, p)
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
			kind := c.text(where, orEmpty(get(x, "type")))
			switch kind {
			case "tmpfs":
				if n := get(get(x, "tmpfs"), "size"); n != nil {
					to += ":size=" + strconv.FormatInt(c.size(where, n), 10)
				}
				s.Tmpfs = append(s.Tmpfs, c.tmpfs(where, to))
				continue
			case "", "volume", "bind":
			default:
				c.problem(where, "unsupported", "type: "+kind, true)
				continue
			}
			if get(get(x, "volume"), "subpath") != nil {
				c.problem(where, "unsupported", "subpath", true)
			}
			if kind == "bind" && from != "" && !strings.ContainsAny(from[:1], "/.~") && (c.pick == nil || from != noFolder) {
				from = "./" + from
			}
			if r := get(x, "read_only"); r != nil && c.boolean(where, r) {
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
		case ofSystem(from):
			c.problem(where, "refused", from, true)
			continue
		case strings.HasPrefix(from, "/var/srv/"):
			m.Folder = path.Clean(from)
		case strings.HasPrefix(from, "/") || strings.HasPrefix(from, "~"):
			// A folder of the computer the file was written for: the person
			// points at theirs.
			c.problem(fmt.Sprintf("%s.%d", where, len(s.Mounts)), "folder_pick", from, true)
		default:
			ro := !m.Write
			m.Write, m.ReadOnly = true, ro
			switch {
			case from == "":
				m.Data = c.dataFor("image "+s.Name+" "+to, to)
			case strings.ContainsAny(from, "/") || from[0] == '.':
				from = path.Clean(from)
				if looksFile(from) {
					c.problem(where, "file_mount", from, true)
				} else if ro {
					// Its author keeps something there that the app only reads.
					c.problem(where, "empty_folder", from, false)
				}
				m.Data = c.dataFor("path "+from, from)
			default:
				m.Data = c.dataFor("volume "+from, from)
			}
		}
		s.Mounts = append(s.Mounts, m)
	}
}

// dataFor: two volumes of a file are two folders, also when their names
// become the same.
func (c *composer) dataFor(key, from string) string {
	if n := c.data[key]; n != "" {
		return n
	}
	if c.data == nil {
		c.data = map[string]string{}
	}
	base := dataName(from)
	name := base
	for i := 2; ; i++ {
		taken := false
		for _, n := range c.data {
			taken = taken || n == name
		}
		if !taken {
			break
		}
		end := "-" + strconv.Itoa(i)
		name = strings.TrimRight(base[:min(len(base), 32-len(end))], "-_") + end
	}
	c.data[key] = name
	return name
}

var fileEnd = regexp.MustCompile(`^\.[A-Za-z][A-Za-z0-9]*$`)

// looksFile: a folder would be made in its place.
func looksFile(p string) bool {
	base := path.Base(p)
	if base == ".env" || base == "Caddyfile" {
		return true
	}
	end := path.Ext(strings.TrimLeft(base, "."))
	return end != ".d" && fileEnd.MatchString(end)
}

// tmpfs with the options we keep.
func (c *composer) tmpfs(where, t string) string {
	dir, opts, has := strings.Cut(t, ":")
	if !has {
		return dir
	}
	var keep []string
	for _, o := range strings.Split(opts, ",") {
		if tmpfsRE.MatchString(o) {
			keep = append(keep, o)
		} else if o != "" {
			c.problem(where, "left_out", o, false)
		}
	}
	if len(keep) == 0 {
		return dir
	}
	return dir + ":" + strings.Join(keep, ",")
}

// restart: everything here runs all the time. What ends by itself would be
// started again and again.
func (c *composer) restart(where, how string) {
	switch name, _, _ := strings.Cut(how, ":"); name {
	case "no", "none", "false":
		c.problem(where, "one_shot", how, true)
	case "on-failure":
		c.problem(where, "always_runs", how, false)
	}
}

func (s *Service) alias(n string) {
	if n != "" && n != s.Name && !slices.Contains(s.Aliases, n) {
		s.Aliases = append(s.Aliases, n)
	}
}

func (c *composer) boolean(where string, n *yaml.Node) bool {
	switch t := c.text(where, n); t {
	case "true", "True", "TRUE":
		return true
	case "false", "False", "FALSE", "":
	default:
		c.problem(where, "value", t, true)
	}
	return false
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
	c.inline = true
	defer func() { c.inline = false }()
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
			off = c.boolean(where, v) || off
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

// ofSystem is a folder of the system itself: there is no other one to point at.
func ofSystem(p string) bool {
	first, _, _ := strings.Cut(strings.TrimPrefix(path.Clean(p), "/"), "/")
	return strings.HasPrefix(p, "/") && (path.Clean(p) == "/" ||
		slices.Contains([]string{"bin", "boot", "dev", "etc", "lib", "lib64", "proc", "run", "sbin", "sys", "usr"}, first)) ||
		path.Clean(p) == "/var/run" || strings.HasPrefix(path.Clean(p), "/var/run/")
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
		// Software for a card works on the processor without one.
		c.problem(where, "left_out", "devices", false)
	}
	if r := get(get(n, "restart_policy"), "condition"); r != nil {
		c.restart(where, c.text(where, r))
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
