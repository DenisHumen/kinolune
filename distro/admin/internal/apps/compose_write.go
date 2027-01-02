// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"bytes"
	"encoding/json"
	"fmt"
	"maps"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"go.yaml.in/yaml/v3"
)

// The other way round (DIST-054): what a person changed in the form is
// written into their Compose file. Only the lines of what changed are
// touched; comments, blank lines and keys the form does not know stay.

// keptSecret stands in a text for a password that is not shown; read back it
// means "the one that is there" (App.Keep).
const keptSecret = "${secret:kept}"

// WriteCompose returns text with the services of a. Whole is false when the
// file is written in a way that cannot be changed piece by piece (or there is
// none): then it is written anew, without the comments.
func WriteCompose(text []byte, a App) (out []byte, whole bool) {
	if len(bytes.TrimSpace(text)) > 0 {
		if out, ok := editCompose(text, a); ok && sameServices(out, a) {
			return out, true
		}
	}
	var b strings.Builder
	b.WriteString("services:\n")
	for _, s := range a.Services {
		for _, l := range serviceLines(s) {
			b.WriteString("  " + l + "\n")
		}
	}
	return []byte(b.String()), false
}

// sameServices: the text read back says the same.
func sameServices(text []byte, a App) bool {
	c, err := ParseCompose(text, nil)
	if err != nil || len(c.App.Services) != len(a.Services) {
		return false
	}
	for _, s := range a.Services {
		i := slices.IndexFunc(c.App.Services, func(x Service) bool { return x.Name == s.Name })
		if i < 0 || !reflect.DeepEqual(bare(c.App.Services[i]), bare(s)) {
			return false
		}
	}
	return true
}

// bare is a service without what a Compose file does not say, and with one
// way to say "none".
func bare(s Service) Service {
	s.Digest = ""
	s.Env, s.Ports = slices.Clone(s.Env), slices.Clone(s.Ports)
	for i := range s.Env {
		s.Env[i].Secret = s.Env[i].Secret && s.Env[i].Value == ""
		s.Env[i].PortOf = ""
	}
	for i := range s.Ports {
		s.Ports[i].Name, s.Ports[i].Inside = "", false
	}
	return normal(s)
}

// editor changes lines. Positions are those of the text it began with.
type editor struct {
	lines []string
	edits []edit
	data  map[string]string // of the whole file
	ok    bool
}

type edit struct {
	from, to int // lines [from, to)
	with     []string
}

func editCompose(text []byte, a App) ([]byte, bool) {
	var doc yaml.Node
	have, err := parseCompose(text, nil)
	if err != nil || yaml.Unmarshal(text, &doc) != nil || bytes.Contains(text, []byte("\t")) && bytes.Contains(text, []byte("\n\t")) {
		return nil, false
	}
	e := &editor{data: have.data, lines: strings.Split(strings.TrimRight(strings.ReplaceAll(string(text), "\r\n", "\n"), "\n"), "\n"), ok: true}
	services := get(doc.Content[0], "services")
	if !block(services) {
		return nil, false
	}
	for i := 0; i < len(services.Content); i += 2 {
		k, n := services.Content[i], services.Content[i+1]
		h := slices.IndexFunc(have.out.App.Services, func(x Service) bool { return x.Name == k.Value })
		if h < 0 {
			continue // behind a profile: we never had it
		}
		w := slices.IndexFunc(a.Services, func(x Service) bool { return x.Name == k.Value })
		if w < 0 {
			from, to := e.span(k)
			e.put(from, to, nil)
			continue
		}
		if reflect.DeepEqual(bare(have.out.App.Services[h]), bare(a.Services[w])) {
			continue
		}
		if !block(n) {
			return nil, false
		}
		e.service(n, bare(have.out.App.Services[h]), bare(a.Services[w]))
	}
	indent := strings.Repeat(" ", services.Content[0].Column-1)
	_, end := e.span(services.Content[len(services.Content)-2])
	for _, s := range a.Services {
		if get(services, s.Name) == nil {
			with := []string{""}
			for _, l := range serviceLines(s) {
				with = append(with, indent+l)
			}
			e.put(end, end, with)
		}
	}
	return e.text(), e.ok
}

// block: a mapping or a list written one entry per line.
func block(n *yaml.Node) bool {
	return n != nil && (n.Kind == yaml.MappingNode || n.Kind == yaml.SequenceNode) && n.Style&yaml.FlowStyle == 0 && len(n.Content) > 0
}

func blankOrComment(l string) bool {
	l = strings.TrimSpace(l)
	return l == "" || strings.HasPrefix(l, "#")
}

// span of an entry that begins at the node: its line and all that are
// indented deeper (the dashes of a list may stand right under their key).
func (e *editor) span(key *yaml.Node) (from, to int) {
	from = key.Line - 1
	to = from + 1
	dash := strings.HasPrefix(strings.TrimLeft(e.lines[from], " "), "- ")
	for i := to; i < len(e.lines); i++ {
		if blankOrComment(e.lines[i]) {
			continue
		}
		in := len(e.lines[i]) - len(strings.TrimLeft(e.lines[i], " "))
		col := key.Column - 1
		if in <= col && !(in == col && !dash && strings.HasPrefix(e.lines[i][in:], "-")) {
			break
		}
		to = i + 1
	}
	return from, to
}

func (e *editor) put(from, to int, with []string) {
	e.edits = append(e.edits, edit{from, to, with})
}

func (e *editor) text() []byte {
	slices.SortStableFunc(e.edits, func(a, b edit) int { return a.from - b.from })
	var out []string
	at := 0
	for _, x := range e.edits {
		if x.from < at {
			e.ok = false // two changes of one place
			break
		}
		out = append(append(out, e.lines[at:x.from]...), x.with...)
		at = x.to
	}
	return []byte(strings.Join(append(out, e.lines[at:]...), "\n") + "\n")
}

// set a key of a mapping to new lines (the first begins with the key); none
// removes it.
func (e *editor) set(m *yaml.Node, key string, with []string) {
	indent := strings.Repeat(" ", m.Content[0].Column-1)
	for i := range with {
		with[i] = indent + with[i]
	}
	for i := 0; i < len(m.Content); i += 2 {
		if k := m.Content[i]; k.Value == key {
			from, to := e.span(k)
			if len(with) > 0 && to == from+1 { // a comment after the value
				if c := m.Content[i+1].LineComment; c != "" && len(with) == 1 {
					with[0] += " " + c
				}
			}
			e.put(from, to, with)
			return
		}
	}
	if len(with) > 0 {
		_, to := e.span(m.Content[len(m.Content)-2])
		e.put(to, to, with)
	}
}

func (e *editor) service(n *yaml.Node, have, want Service) {
	for _, f := range fields {
		if reflect.DeepEqual(f.of(have), f.of(want)) {
			continue
		}
		if limits := get(get(get(n, "deploy"), "resources"), "limits"); f.limit != "" && block(limits) && get(limits, f.limit) != nil {
			with := f.lines(want)
			if len(with) > 0 {
				with[0] = f.limit + with[0][len(f.key):]
			}
			e.set(limits, f.limit, with)
			continue
		}
		if f.items == nil || !e.items(get(n, f.key), f, want) {
			e.set(n, f.key, f.lines(want))
		}
	}
}

// items changes single entries of a list (or of the variables) and leaves
// the others with their comments. False: it must be written whole.
func (e *editor) items(v *yaml.Node, f field, want Service) bool {
	if !block(v) || len(f.items(want)) == 0 {
		return false
	}
	type entry struct {
		id, text string
	}
	step, mapping := 1, v.Kind == yaml.MappingNode
	if mapping {
		step = 2
	}
	indent := strings.Repeat(" ", v.Column-1)
	render := func(it item) string {
		if mapping {
			return indent + it.pair
		}
		return indent + "- " + it.line
	}
	left := f.items(want)
	first := v.Content[0].Line - 1
	end := first
	var out []string
	for i := 0; i < len(v.Content); i += step {
		k := *v.Content[i]
		k.Column = v.Column // of the dash
		from, to := e.span(&k)
		if from < end {
			return false // two entries in one line
		}
		out = append(out, e.lines[end:from]...)
		end = to
		// What this one entry says alone.
		one := *v
		one.Content = v.Content[i : i+step]
		c := &composer{data: maps.Clone(e.data)}
		s := Service{Name: want.Name}
		f.read(c, &one, &s)
		said := f.items(s)
		all := true
		for _, x := range said {
			all = all && slices.Contains(left, x)
		}
		switch {
		case all: // also one that we leave out, like the time zone of the computer
			out = append(out, e.lines[from:to]...)
			for _, x := range said {
				left = slices.DeleteFunc(left, func(y item) bool { return x == y })
			}
		case len(said) == 1:
			if j := slices.IndexFunc(left, func(y item) bool { return y.id == said[0].id }); j >= 0 {
				out = append(out, render(left[j]))
				left = slices.Delete(left, j, j+1)
			}
		}
	}
	for _, x := range left {
		out = append(out, render(x))
	}
	e.put(first, end, out)
	return true
}

// item of a list: id stays when its value changes.
type item struct {
	id, line, pair string
}

// field of a service and its key in a Compose file.
type field struct {
	key   string
	limit string // its other name, under deploy.resources.limits
	of    func(Service) any
	lines func(Service) []string
	items func(Service) []item
	read  func(*composer, *yaml.Node, *Service)
}

var fields = []field{
	one("image", func(s Service) string { return s.Image }),
	list("entrypoint", func(s Service) []string { return s.Entrypoint }),
	list("command", func(s Service) []string { return s.Command }),
	one("user", func(s Service) string { return s.User }),
	one("hostname", func(s Service) string { return s.Hostname }),
	{key: "networks", of: func(s Service) any { return s.Aliases }, lines: func(s Service) []string {
		if len(s.Aliases) == 0 {
			return nil
		}
		return []string{"networks:", "  default:", "    aliases: " + flow(s.Aliases)}
	}},
	one("working_dir", func(s Service) string { return s.WorkDir }),
	many("environment", func(s Service) any { return s.Env }, func(s Service) []item {
		var out []item
		for _, e := range s.Env {
			v := escape(e.Value)
			if e.Secret && e.Value == "" {
				v = keptSecret
			}
			value := scalarOf(v)
			if value == v && v == "" {
				value = `""`
			}
			out = append(out, item{e.Name, scalarOf(e.Name + "=" + v), scalarOf(e.Name) + ": " + value})
		}
		return out
	}, func(c *composer, n *yaml.Node, s *Service) { c.environment("", n, s) }),
	many("ports", func(s Service) any { return s.Ports }, func(s Service) []item {
		var out []item
		for _, p := range s.Ports {
			t := fmt.Sprintf("%d:%d", p.Host, p.Container)
			id := strconv.Itoa(p.Container)
			if p.Proto != "" {
				t += "/" + p.Proto
				id += "/" + p.Proto
			}
			out = append(out, item{id: id, line: quote(t)})
		}
		return out
	}, func(c *composer, n *yaml.Node, s *Service) { c.ports("", n, s) }),
	many("volumes", func(s Service) any { return s.Mounts }, func(s Service) []item {
		var out []item
		for _, m := range s.Mounts {
			t := "./" + m.Data + ":" + m.Target
			if m.Data == "" {
				t = m.Folder + ":" + m.Target
			}
			if m.Data == "" && !m.Write || m.ReadOnly {
				t += ":ro"
			}
			out = append(out, item{id: m.Target, line: scalarOf(escape(t))})
		}
		return out
	}, func(c *composer, n *yaml.Node, s *Service) { c.volumes("", n, s) }),
	many("tmpfs", func(s Service) any { return s.Tmpfs }, func(s Service) []item {
		var out []item
		for _, t := range s.Tmpfs {
			dir, _, _ := strings.Cut(t, ":")
			out = append(out, item{id: dir, line: scalarOf(escape(t))})
		}
		return out
	}, func(c *composer, n *yaml.Node, s *Service) {
		for _, t := range c.list("", n) {
			s.Tmpfs = append(s.Tmpfs, c.tmpfs("", t))
		}
	}),
	{key: "depends_on", of: func(s Service) any { return s.After }, lines: func(s Service) []string {
		if len(s.After) == 0 {
			return nil
		}
		out := []string{"depends_on:"}
		for _, n := range s.After {
			cond := "service_started"
			if n.Healthy {
				cond = "service_healthy"
			}
			out = append(out, "  "+scalarOf(n.Name)+":", "    condition: "+cond)
		}
		return out
	}},
	{key: "healthcheck", of: func(s Service) any { return s.Health }, lines: func(s Service) []string {
		h := s.Health
		if h == nil {
			return nil
		}
		test := append([]string{"CMD"}, h.Test...)
		if h.Shell {
			test[0] = "CMD-SHELL"
		}
		out := []string{"healthcheck:", "  test: " + flow(test)}
		for _, x := range []struct {
			key string
			n   int
		}{{"interval", h.Interval}, {"timeout", h.Timeout}, {"start_period", h.Start}} {
			if x.n > 0 {
				out = append(out, fmt.Sprintf("  %s: %ds", x.key, x.n))
			}
		}
		if h.Retries > 0 {
			out = append(out, fmt.Sprintf("  retries: %d", h.Retries))
		}
		return out
	}},
	limited(one("mem_limit", func(s Service) string { return bytesOf(s.Memory) }), "memory"),
	limited(one("cpus", func(s Service) string {
		if s.CPUs == 0 {
			return ""
		}
		return strconv.FormatFloat(s.CPUs, 'f', -1, 64)
	}), "cpus"),
	{key: "init", of: func(s Service) any { return s.Init }, lines: func(s Service) []string {
		if !s.Init {
			return nil
		}
		return []string{"init: true"}
	}},
	one("shm_size", func(s Service) string { return bytesOf(s.Shm) }),
	{key: "devices", of: func(s Service) any { return s.GPU }, lines: func(s Service) []string {
		if !s.GPU {
			return nil
		}
		return []string{"devices:", "  - /dev/dri"}
	}},
	one("stop_grace_period", func(s Service) string {
		if s.StopSeconds == 0 {
			return ""
		}
		return strconv.Itoa(s.StopSeconds) + "s"
	}),
}

func one(key string, of func(Service) string) field {
	return field{key: key, of: func(s Service) any { return of(s) }, lines: func(s Service) []string {
		if of(s) == "" {
			return nil
		}
		return []string{key + ": " + scalarOf(escape(of(s)))}
	}}
}

func limited(f field, name string) field {
	f.limit = name
	return f
}

func list(key string, of func(Service) []string) field {
	return field{key: key, of: func(s Service) any { return of(s) }, lines: func(s Service) []string {
		if len(of(s)) == 0 {
			return nil
		}
		return []string{key + ": " + flow(of(s))}
	}}
}

func many(key string, of func(Service) any, items func(Service) []item, read func(*composer, *yaml.Node, *Service)) field {
	return field{key: key, of: of, items: items, read: read, lines: func(s Service) []string {
		list := items(s)
		if len(list) == 0 {
			return nil
		}
		out := []string{key + ":"}
		for _, x := range list {
			if x.pair != "" {
				out = append(out, "  "+x.pair)
			} else {
				out = append(out, "  - "+x.line)
			}
		}
		return out
	}}
}

func serviceLines(s Service) []string {
	s = bare(s)
	out := []string{scalarOf(s.Name) + ":"}
	for _, f := range fields {
		for _, l := range f.lines(s) {
			out = append(out, "  "+l)
		}
	}
	return out
}

// escape: a dollar sign begins a variable in Compose.
func escape(s string) string { return strings.ReplaceAll(s, "$", "$$") }

func bytesOf(n int64) string {
	if n == 0 {
		return ""
	}
	units := []string{"b", "k", "m", "g", "t"}
	i := 0
	for ; i < len(units)-1 && n%1024 == 0; i++ {
		n /= 1024
	}
	return strconv.FormatInt(n, 10) + units[i]
}

// quote as JSON does, which YAML reads too.
func quote(s string) string {
	var b bytes.Buffer
	e := json.NewEncoder(&b)
	e.SetEscapeHTML(false)
	_ = e.Encode(s)
	return strings.TrimSpace(b.String())
}

var unquoted = regexp.MustCompile(`^[\p{L}\p{N}_./$][\p{L}\p{N}_./$@%+=:{}\- ]*$`)

// scalarOf a string, with quotes only when YAML would read something else.
func scalarOf(s string) string {
	var v any
	if unquoted.MatchString(s) && yaml.Unmarshal([]byte("k: "+s), &v) == nil {
		if m, ok := v.(map[string]any); ok && m["k"] == s {
			return s
		}
	}
	return quote(s)
}

func flow(list []string) string {
	var out []string
	for _, s := range list {
		out = append(out, quote(escape(s)))
	}
	return "[" + strings.Join(out, ", ") + "]"
}
