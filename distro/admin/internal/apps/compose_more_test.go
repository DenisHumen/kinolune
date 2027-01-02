// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"
)

func one1(t *testing.T, service string, values map[string]string) (Service, []string, App) {
	t.Helper()
	c := compose(t, "services:\n  web:\n    image: x\n    "+strings.ReplaceAll(service, "\n", "\n    ")+"\n", values)
	return c.App.Services[0], codes(c.Problems), c.App
}

func data(s Service) string {
	var out []string
	for _, m := range s.Mounts {
		x := m.Data
		if m.ReadOnly {
			x += ":ro"
		}
		out = append(out, x)
	}
	return strings.Join(out, " ")
}

// What Docker does with a file happens here too, or the person is told.
func TestComposeMeansTheSame(t *testing.T) {
	s, p, _ := one1(t, "volumes: [/data, 'data:/b', './data:/c', './Data:/d', '../data:/e', './data/:/f', 'data:/g:ro']", nil)
	if got := data(s); got != "data data-2 data-3 data-4 data-5 data-3 data-2:ro" || len(p) > 0 {
		t.Error("volumes:", got, p)
	}
	s, p, _ = one1(t, "environment: {A: 'x://${U:-${V:-me}}@h', B: '${X:-{}}', C: '${SET:+yes}${NO:+no}', D: '$$${SET}$'}", map[string]string{"SET": "1"})
	var got []string
	for _, e := range s.Env {
		got = append(got, e.Value)
	}
	if !slices.Equal(got, []string{"x://me@h", "{}", "yes", "$1$"}) || len(p) > 0 {
		t.Error(got, p)
	}
	if _, p, _ = one1(t, "environment: {A: '${X'}", nil); len(p) != 1 || !strings.HasPrefix(p[0], "variable") {
		t.Error(p)
	}
	for in, want := range map[string]string{
		"ports: [{target: 5432, published: 5432, host_ip: 127.0.0.1}]":                          "port_local 5432:5432",
		"ports: ['127.0.0.1:5432:5432']":                                                        "port_local 5432:5432",
		"ports: ['[::1]:81:80']":                                                                "port_local 81:80",
		"ports: ['192.168.1.5:81:81']":                                                          "port_address 192.168.1.5",
		"restart: \"no\"":                                                                       "one_shot no",
		"restart: on-failure:3":                                                                 "always_runs on-failure:3",
		"deploy: {restart_policy: {condition: none}}":                                           "one_shot none",
		"volumes: ['./nginx.conf:/etc/nginx/nginx.conf:ro']":                                    "file_mount nginx.conf",
		"volumes: ['./.env:/app/.env']":                                                         "file_mount .env",
		"volumes: ['./conf.d:/etc/x/conf.d:ro']":                                                "empty_folder conf.d",
		"volumes: [{type: image, source: nginx, target: /x}]":                                   "unsupported type: image",
		"volumes: [{type: volume, source: d, target: /x, volume: {subpath: s}}]":                "unsupported subpath",
		"volumes: [{type: bind, source: /var/srv/pools/t/media, target: /m, read_only: maybe}]": "value maybe",
		"volumes: [{type: volume, source: d, target: /x, volume: {nocopy: true}}]":              "",
		"tmpfs: ['/run:exec,size=1g,suid']":                                                     "left_out suid",
		"privileged: True":                                                                      "refused privileged",
		"depends_on: {x: {condition: service_started, required: False}}":                        "",
		"depends_on: [x]":                                                                       "no_service x",
	} {
		if _, p, _ := one1(t, in, nil); strings.Join(p, "; ") != want {
			t.Errorf("%s: %v, want %s", in, p, want)
		}
	}
	s, _, _ = one1(t, "volumes: [{type: bind, source: /var/srv/pools/t/media, target: /m, read_only: True}]\ntmpfs: ['/run:exec,size=1g']\nhostname: rabbit\ncontainer_name: my_db\nnetworks: {default: {aliases: [database, web]}}", nil)
	if s.Mounts[0].Write || s.Tmpfs[0] != "/run:exec,size=1g" || s.Hostname != "rabbit" || !slices.Equal(s.Aliases, []string{"my_db", "database"}) {
		t.Errorf("%+v", s)
	}
	s, p, _ = one1(t, "entrypoint: []\ncommand: [sh, -c, x]", nil)
	if !slices.Equal(s.Entrypoint, []string{"sh"}) || !slices.Equal(s.Command, []string{"-c", "x"}) || len(p) > 0 {
		t.Errorf("%+v %v", s, p)
	}
	c := compose(t, "services:\n  web: {image: x}\n  tool: {image: y, profiles: [debug]}\nvolumes: {old: {external: true}}\n", nil)
	if len(c.App.Services) != 1 || !slices.Equal(codes(c.Problems), []string{"external old", "profile tool"}) {
		t.Errorf("%+v", c)
	}
}

func TestPasswordsOutsideTheirVariable(t *testing.T) {
	values := map[string]string{"DB_PASSWORD": "hunter22", "REDIS_PASSWORD": "r3d1s-pw"}
	s, p, a := one1(t, `environment: {DATABASE_URL: "x ${DB_PASSWORD}", OTHER: "postgres://u:${DB_PASSWORD}@db/x", MYSQL_PWD: abc, AUTH_ENABLED: "true", PLAIN: hello, COPY: "host=db pw=literal-pw", A_SECRET: literal-pw}
command: redis-server --requirepass ${REDIS_PASSWORD}
healthcheck: {test: "redis-cli -a ${REDIS_PASSWORD} ping"}`, values)
	if len(p) > 0 {
		t.Fatal(p)
	}
	var shown []string
	for _, e := range s.Env {
		if !e.Secret {
			shown = append(shown, e.Name)
		}
	}
	if !slices.Equal(shown, []string{"AUTH_ENABLED", "PLAIN"}) {
		t.Error(shown)
	}
	a.ID, a.Title, a.Pool = "web", "Web", "tank"
	out, _ := json.Marshal(a.Hide())
	if strings.Contains(string(out), "r3d1s-pw") || strings.Contains(string(out), "hunter22") {
		t.Errorf("%s", out)
	}
	unit := ""
	for _, f := range testRender.Render(a) {
		unit += f.Text
	}
	if !strings.Contains(unit, `Exec="redis-server" "--requirepass" "r3d1s-pw"`) || !strings.Contains(unit, "redis-cli -a r3d1s-pw ping") {
		t.Error(unit)
	}
	// It comes back from the browser without them.
	b := a.Hide()
	if b.Keep(a) || b.Secrets[0].Value != "r3d1s-pw" {
		t.Errorf("%+v", b)
	}
	// Whoever changes what runs must give the password.
	b = a.Hide()
	b.Services[0].Entrypoint = []string{"sh", "-c", "env"}
	if !b.Keep(a) {
		t.Error("the passwords went into another command")
	}
	b = a.Hide()
	b.Services[0].Memory = 1 << 30
	if b.Keep(a) {
		t.Error("a limit needs the password")
	}
}

// A taken port moves together with what repeats it.
func TestCatalogPortsGoAlong(t *testing.T) {
	s := newSystem(t)
	s.m.Busy = func() map[string]bool { return map[string]bool{"8090/tcp": true, "6881/udp": true, "2222/tcp": true} }
	for id, want := range map[string][]string{"qbittorrent": {"WEBUI_PORT=8091", "TORRENTING_PORT=6882"}, "forgejo": {"FORGEJO__server__SSH_PORT=2223"}} {
		e, _ := Find(id)
		c, err := e.Make(map[string]string{}, 990)
		if err != nil {
			t.Fatal(err)
		}
		a := c.App
		s.m.ports(&a)
		var env []string
		for _, x := range a.Services[0].Env {
			env = append(env, x.Name+"="+x.Value)
		}
		for _, w := range want {
			if !slices.Contains(env, w) {
				t.Errorf("%s: no %s in %v", id, w, env)
			}
		}
		if p := a.Services[0].Ports; id == "qbittorrent" && (p[0].Container != 8091 || p[1] != (Port{Host: 6882, Container: 6882, Name: "6881", Inside: true}) || a.Web.Port != 8091) ||
			id == "forgejo" && p[1].Container != 22 {
			t.Errorf("%s: %+v", id, p)
		}
	}
}

func TestUnitsKeepNamesAndTime(t *testing.T) {
	a := good()
	a.Services[0].Name = "my_db"
	a.Services[0].Aliases = []string{"Old.name"}
	a.Services[0].Health = &Health{Test: []string{"true"}}
	a.Services[0].Mounts = []Mount{{Data: "x", Target: "/x", ReadOnly: true}}
	text := ""
	for _, f := range testRender.Render(a) {
		text += f.Text
	}
	for _, want := range []string{"HostName=my-db\n", "NetworkAlias=my_db\nNetworkAlias=Old.name\n", "Timezone=local\n", "HealthStartPeriod=900s\n", "/data-x:/x:ro,", "SuccessExitStatus=130 137 143\n"} {
		if !strings.Contains(text, want) {
			t.Errorf("no %q", want)
		}
	}
	a.Services[0].Env = []Env{{Name: "TZ", Value: "UTC"}}
	for _, f := range testRender.Render(a) {
		if strings.Contains(f.Text, "Timezone") {
			t.Error("two time zones")
		}
	}
	// s6, the base of many images, has to be the first process (paperless,
	// linuxserver.io): the small init comes only when the file asks for it.
	for _, on := range []bool{false, true} {
		b := good()
		b.Services[0].Init = on
		text := ""
		for _, f := range testRender.Render(b) {
			text += f.Text
		}
		if strings.Contains(text, "RunInit") != on {
			t.Errorf("init %v: %s", on, text)
		}
		file, _ := WriteCompose(nil, b)
		if strings.Contains(string(file), "init: true") != on || !sameServices(file, b) {
			t.Errorf("init %v: %s", on, file)
		}
	}
	a.Title = `Files\`
	a.Services[0].WorkDir = `/a\`
	if p := codes(a.Check(testRoots)); !slices.Equal(p, []string{`path /a\`, "title"}) {
		t.Error(p)
	}
}
