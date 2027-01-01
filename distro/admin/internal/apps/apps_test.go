// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
	"testing"
)

var testRoots = FolderRoots{Media: "/var/srv/media", Pools: "/var/srv/pools"}

var testRender = RenderConfig{Quadlets: "/etc/containers/systemd/kinolune", Units: "/etc/systemd/system", State: "/var/lib/alpha/apps",
	Pools: "/var/srv/pools", Folders: "/run/kinolune-apps", Helper: "/usr/libexec/alpha/alpha-admin-priv", PeopleID: 990, LocalTime: true}

func codes(list []Problem) []string {
	var out []string
	for _, p := range list {
		out = append(out, strings.TrimSpace(p.Code+" "+p.Value))
	}
	slices.Sort(out)
	return out
}

func compose(t *testing.T, text string, values map[string]string) Composed {
	t.Helper()
	c, err := ParseCompose([]byte(text), values)
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestEveryCatalogAppIsWhole(t *testing.T) {
	all, err := Catalog()
	if err != nil || len(all) < 10 {
		t.Fatalf("%d entries, %v", len(all), err)
	}
	ports := map[int]string{}
	for _, e := range all {
		folders := map[string]string{}
		for k, f := range e.Folders {
			folders[k] = "/var/srv/pools/tank/media"
			for _, l := range []string{"en", "ru", "uk"} {
				if f.About[l] == "" {
					t.Errorf("%s: folder %s has no %s text", e.ID, k, l)
				}
			}
		}
		for _, l := range []string{"en", "ru", "uk"} {
			if e.About[l] == "" || e.What[l] == "" || len(e.First) > 0 && e.First[l] == "" {
				t.Errorf("%s: no %s text", e.ID, l)
			}
		}
		if !ValidID(e.ID) || e.License == "" || !strings.HasPrefix(e.Site, "https://") || !slices.Contains(Categories, e.Category) {
			t.Errorf("%s: %+v", e.ID, e)
		}
		for _, with := range []map[string]string{folders, {}} {
			c, err := e.Make(with, 990)
			if err != nil {
				t.Fatal(err)
			}
			for k, f := range e.Folders {
				if len(with) == 0 && !f.Optional && !slices.Contains(c.Problems, Problem{Where: "folders." + k, Code: "folder_missing", Fatal: true}) {
					t.Errorf("%s: a folder is missing and nothing says so", e.ID)
				}
			}
			a := c.App
			a.ID, a.Pool = e.ID, "tank"
			if len(with) > 0 && len(c.Problems) > 0 {
				t.Errorf("%s: %v", e.ID, c.Problems)
			}
			if p := a.Check(testRoots); len(p) > 0 {
				t.Errorf("%s: %v", e.ID, p)
			}
			if len(with) > 0 && len(a.Folders()) == 0 && len(e.Folders) > 0 {
				t.Errorf("%s: the folder is mounted nowhere", e.ID)
			}
			for _, f := range testRender.Render(a) {
				if regexp.MustCompile(`\$\{|password:`).MatchString(f.Text) {
					t.Errorf("%s: %s has an open variable", e.ID, f.Path)
				}
			}
		}
		if other := ports[e.Web.Port]; other != "" {
			t.Errorf("%s and %s have the same port", e.ID, other)
		}
		ports[e.Web.Port] = e.ID
	}
}

func TestCatalogPasswordsAreTheSameInsideOneAppOnly(t *testing.T) {
	e, _ := Find("immich")
	get := func() (server, db string) {
		c, _ := e.Make(nil, 990)
		for _, s := range c.App.Services {
			for _, v := range s.Env {
				switch v.Name {
				case "DB_PASSWORD":
					server = v.Value
				case "POSTGRES_PASSWORD":
					db = v.Value
				}
			}
		}
		return server, db
	}
	a, b := get()
	c, _ := get()
	if a != b || len(a) != 32 || a == c {
		t.Errorf("%q %q %q", a, b, c)
	}
}

func TestComposeOfPeople(t *testing.T) {
	c := compose(t, `
version: "3.9"
x-env: &env
  TZ: ${TZ:-Europe/Kyiv}
services:
  web:
    image: example/web:1
    container_name: web
    restart: unless-stopped
    command: serve --name "my site" --dir '/a b'
    environment:
      <<: *env
      API_TOKEN: $TOKEN
      PRICE: 5$$
    ports:
      - 8080:80
      - "9000-9001:9000-9001/udp"
      - target: 443
        published: 8443
    volumes:
      - ./config:/config
      - db_data:/var/lib/db
      - /var/srv/pools/tank/media/Films:/films:ro
      - /etc/localtime:/etc/localtime:ro
    depends_on:
      db:
        condition: service_healthy
    deploy:
      resources:
        limits: { memory: 512M, cpus: "1.5" }
    devices: ["/dev/dri:/dev/dri"]
  db:
    image: postgres:18
    environment:
      - POSTGRES_PASSWORD=${TOKEN}
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $$POSTGRES_USER"]
      interval: 1m30s
volumes:
  db_data:
`, map[string]string{"TOKEN": "t0k"})
	if len(c.Problems) > 0 || len(c.Asks) > 0 {
		t.Fatal(c.Problems, c.Asks)
	}
	w, db := c.App.Services[0], c.App.Services[1]
	if got := strings.Join(w.Command, "|"); got != "serve|--name|my site|--dir|/a b" {
		t.Error(got)
	}
	env := map[string]Env{}
	for _, e := range w.Env {
		env[e.Name] = e
	}
	if env["TZ"].Value != "Europe/Kyiv" || env["PRICE"].Value != "5$" || !env["API_TOKEN"].Secret || env["API_TOKEN"].Value != "t0k" {
		t.Errorf("%+v", w.Env)
	}
	if len(w.Ports) != 4 || w.Ports[2] != (Port{Host: 9001, Container: 9001, Proto: "udp"}) || w.Ports[3].Host != 8443 {
		t.Errorf("%+v", w.Ports)
	}
	want := []Mount{{Data: "config", Target: "/config", Write: true}, {Data: "db_data", Target: "/var/lib/db", Write: true}, {Folder: "/var/srv/pools/tank/media/Films", Target: "/films"}}
	if !slices.Equal(w.Mounts, want) {
		t.Errorf("%+v", w.Mounts)
	}
	if w.Memory != 512<<20 || w.CPUs != 1.5 || !w.GPU || !slices.Equal(w.After, []Needs{{"db", true}}) {
		t.Errorf("%+v", w)
	}
	if db.Health.Interval != 90 || !db.Health.Shell || db.Health.Test[0] != "pg_isready -U $POSTGRES_USER" {
		t.Errorf("%+v", db.Health)
	}
}

// Everything that reaches for the computer is refused with a word why.
func TestComposeMayNotReachTheComputer(t *testing.T) {
	c := compose(t, `
services:
  a:
    image: x
    privileged: true
    network_mode: host
    pid: host
    cap_add: [SYS_ADMIN]
    security_opt: [apparmor=unconfined, "no-new-privileges:true"]
    devices: [/dev/sda]
    userns_mode: host
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - /:/host
      - ~/x:/x
  b:
    build: .
    env_file: .env
    made_up: 1
secrets: {}
`, nil)
	got := strings.Join(codes(c.Problems), "; ")
	want := "build; device /dev/sda; env_file .env; folder_pick ~/x; refused /; refused /var/run/docker.sock; refused apparmor=unconfined; refused cap_add SYS_ADMIN; refused network_mode host; refused pid host; refused privileged; refused userns_mode host; unsupported made_up; unsupported secrets"
	if got != want {
		t.Errorf("got  %s\nwant %s", got, want)
	}
	for _, p := range c.Problems {
		if !p.Fatal {
			t.Errorf("only a hint: %v", p)
		}
	}
}

func TestComposeAsksForVariables(t *testing.T) {
	c := compose(t, "services:\n  a:\n    image: x:${TAG}\n    environment: [HOME_URL, 'B=${B:?set it}']\n", nil)
	if !slices.Equal(c.Asks, []string{"TAG", "HOME_URL", "B"}) {
		t.Error(c.Asks)
	}
	// What only the catalog may write.
	c = compose(t, "services:\n  a:\n    image: x\n    environment: {P: '${password:db}'}\n", nil)
	if len(c.Problems) == 0 {
		t.Error("a person's file made a password")
	}
}

func TestComposeBombAndNonsense(t *testing.T) {
	bomb := "a: &a [x,x,x,x,x,x,x,x,x,x]\n"
	for i, n := range "bcdefgh" {
		p := string("abcdefgh"[i])
		bomb += string(n) + ": &" + string(n) + " [" + strings.TrimSuffix(strings.Repeat("*"+p+",", 10), ",") + "]\n"
	}
	for _, s := range []string{bomb, "", "- a", "text", "a: [", "a: &a\n  b: *a\n", strings.Repeat("#", maxCompose+1)} {
		if _, err := ParseCompose([]byte(s), nil); err == nil {
			t.Errorf("taken: %.40q", s)
		}
	}
}

func FuzzCompose(f *testing.F) {
	f.Add("services:\n  a:\n    image: x\n    ports: ['1:2']\n    command: 'a \"b'\n")
	f.Add("services: {a: {image: x, volumes: [{type: bind, source: /x, target: /y}], healthcheck: {test: [CMD, a]}}}")
	f.Fuzz(func(t *testing.T, s string) {
		c, err := ParseCompose([]byte(s), nil)
		if err != nil {
			return
		}
		a := c.App
		a.ID, a.Title, a.Pool = "x", "x", "tank"
		if len(a.Check(testRoots)) > 0 {
			return
		}
		// What passed the check is one key per line in the unit.
		for _, file := range testRender.Render(a) {
			for _, l := range strings.Split(file.Text, "\n") {
				if k, _, _ := strings.Cut(l, "="); l != "" && !file.Secret && !regexp.MustCompile(`^(#.*|\[[A-Za-z]+\]|[A-Z][A-Za-z0-9]+)$`).MatchString(k) {
					t.Fatalf("line %q of %s", l, file.Path)
				}
			}
		}
	})
}

func good() App {
	return App{ID: "web", Title: "Web", Pool: "tank", Services: []Service{{Name: "main", Image: "nginx"}}}
}

func TestCheckFindsTheField(t *testing.T) {
	if p := good().Check(testRoots); len(p) > 0 {
		t.Fatal(p)
	}
	for want, change := range map[string]func(a *App){
		"title: title":                               func(a *App) { a.Title = "a\nPrivileged=true" },
		"services.main.image: image a b":             func(a *App) { a.Services[0].Image = "a b" },
		"services.main.image: image -v":              func(a *App) { a.Services[0].Image = "-v" },
		"services.main.user: user -1":                func(a *App) { a.Services[0].User = "-1" },
		"services.main.env.0: env_value A":           func(a *App) { a.Services[0].Env = []Env{{Name: "A", Value: "1\nB=2"}} },
		"services.main.env.0: env_name A B":          func(a *App) { a.Services[0].Env = []Env{{Name: "A B"}} },
		"services.main.ports.0: port_system 443":     func(a *App) { a.Services[0].Ports = []Port{{Host: 443, Container: 1}} },
		"services.main.ports.1: twice 90":            func(a *App) { a.Services[0].Ports = []Port{{Host: 90, Container: 1}, {Host: 90, Container: 2}} },
		"services.main.mounts.0: path /a:/b":         func(a *App) { a.Services[0].Mounts = []Mount{{Data: "x", Target: "/a:/b"}} },
		"services.main.mounts.0: path /a/../b":       func(a *App) { a.Services[0].Mounts = []Mount{{Data: "x", Target: "/a/../b"}} },
		"services.main.mounts.0: name ../x":          func(a *App) { a.Services[0].Mounts = []Mount{{Data: "../x", Target: "/a"}} },
		"services.main.mounts.0: folder_closed /etc": func(a *App) { a.Services[0].Mounts = []Mount{{Folder: "/etc", Target: "/a"}} },
		"services.main.mounts.0: folder_read_only /var/srv/media": func(a *App) {
			a.Services[0].Mounts = []Mount{{Folder: "/var/srv/media", Target: "/a", Write: true}}
		},
		"services.main.after: loop main":    func(a *App) { a.Services[0].After = []Needs{{Name: "main"}} },
		"services.main.after: no_service x": func(a *App) { a.Services[0].After = []Needs{{Name: "x"}} },
		"services.main.memory: memory":      func(a *App) { a.Services[0].Memory = 5 },
		"web: port 90":                      func(a *App) { a.Web = &Web{Port: 90} },
		"id: id a.b":                        func(a *App) { a.ID = "a.b" },
	} {
		a := good()
		change(&a)
		p := a.Check(testRoots)
		if want == "services.main.after: loop main" {
			p = slices.DeleteFunc(p, func(x Problem) bool { return x.Code != "loop" })
			want = "services.main.after: loop main"
		}
		if len(p) != 1 || p[0].Error() != want {
			t.Errorf("%v, want %s", p, want)
		}
	}
}

func TestFoldersThatMayBeGiven(t *testing.T) {
	for p, want := range map[string]bool{
		"/var/srv/media": true, "/var/srv/media/Films": true, "/var/srv/pools/tank/media": true, "/var/srv/pools/tank/photos/2026": true,
		"/var/srv/pools/tank/shares/Docs": true, "/var/srv/pools/tank/shares": false, "/var/srv/pools/tank": false,
		"/var/srv/pools/tank/backups/x": false, "/var/srv/pools/tank/apps/x": false, "/var/srv/users/anna": false,
		"/var/srv/media/../users": false, "/var/srv/media/.snapshots": false, "/var/srv/pools/tank/shares/Docs/.trash": false,
		"/": false, "var/srv/media": false, "/var/srv/mediax": false, "/var/srv/media/a:b": false,
	} {
		if got := testRoots.Allowed(p); got != want {
			t.Errorf("%s: %v", p, got)
		}
	}
}

func TestUnits(t *testing.T) {
	a := App{ID: "web", Title: "50% off $HOME", Pool: "tank", Services: []Service{{
		Name: "main", Image: "nginx:1.29", Digest: "sha256:" + strings.Repeat("a", 64), User: "1000:1000",
		Command: []string{"sh", "-c", `echo "$A" 100% \n`}, Env: []Env{{Name: "A", Value: "it's $5", Secret: true}},
		Ports:  []Port{{Host: 8080, Container: 80}},
		Mounts: []Mount{{Data: "db", Target: "/db", Write: true}, {Folder: "/var/srv/pools/big/media", Target: "/films"}},
		Health: &Health{Test: []string{"curl -f http://localhost/$X"}, Shell: true, Interval: 30},
		Memory: 1 << 30, CPUs: 1.5,
	}}}
	files := map[string]string{}
	for _, f := range testRender.Render(a) {
		files[f.Path] = f.Text
		if strings.Contains(f.Text, "it's") != f.Secret { // the variables
			t.Errorf("the secret and %s", f.Path)
		}
	}
	u := files["/etc/containers/systemd/kinolune/web/kinolune-app-web.main.container"]
	for _, want := range []string{
		"\nDescription=Kinolune OS app: 50%% off $$HOME, main\n",
		"\nImage=docker.io/library/nginx@sha256:" + strings.Repeat("a", 64) + "\n",
		"\nUserNS=auto:size=131072\n", "\nNoNewPrivileges=true\n", "\nUser=1000\nGroup=1000\n",
		"\n" + `Exec="sh" "-c" "echo \"$$A\" 100%% \\n"` + "\n",
		"\nPublishPort=8080:80/tcp\n", "\nGroupAdd=990\n", "\nMemory=1073741824\n", "\nPodmanArgs=--cpus=1.5\n",
		"\nVolume=/run/kinolune-apps/web/data-db:/db:rw,nosuid,nodev,idmap=uids=@1879048192-0-65536#@0-65536-65536;gids=@1879048192-0-990#@990-990-1#@1879049183-991-64545#@0-65536-990#@991-66527-64545\n",
		"\nVolume=/run/kinolune-apps/web/0:/films:ro,",
		"\n" + `HealthCmd=["CMD-SHELL","curl -f http://localhost/$$X"]` + "\n",
		"\nRequires=kinolune-app-web-folders.service alpha-apps-firewall.service\n",
	} {
		if !strings.Contains(u, want) {
			t.Errorf("no %q in\n%s", want, u)
		}
	}
	f := files["/etc/systemd/system/kinolune-app-web-folders.service"]
	if !strings.Contains(f, `RequiresMountsFor="/var/srv/pools/tank"`) || !strings.Contains(f, `RequiresMountsFor="/var/srv/pools/big"`) {
		t.Error(f)
	}
}

// Every number of the container has one owner on the disk and back.
func TestOwnersAreOneToOne(t *testing.T) {
	for _, g := range []int{1, 990, 65000} {
		c := testRender
		c.PeopleID = g
		for _, part := range strings.Split(strings.TrimPrefix(c.idmap(), "idmap="), ";") {
			disk, inside := 0, 0
			type span struct{ from, n int }
			var d, in []span
			_, list, _ := strings.Cut(part, "=")
			for _, x := range strings.Split(list, "#") {
				var a, b, n int
				if _, err := sscan(x, &a, &b, &n); err != nil || n < 0 {
					t.Fatal(x, err)
				}
				disk, inside = disk+n, inside+n
				d, in = append(d, span{a, n}), append(in, span{b, n})
			}
			// The people's group is itself: it takes the place of two.
			if want := 2*ids - strings.Count(part, "gids"); inside != want || disk != want {
				t.Errorf("%s: %d numbers", part, inside)
			}
			for _, l := range [][]span{d, in} {
				slices.SortFunc(l, func(a, b span) int { return a.from - b.from })
				for i := 1; i < len(l); i++ {
					if l[i-1].from+l[i-1].n > l[i].from {
						t.Errorf("%s: overlap", part)
					}
				}
			}
		}
	}
}

func TestNames(t *testing.T) {
	taken := map[string]bool{"immich": true, "immich-2": true}
	for title, want := range map[string]string{"Immich": "immich-3", "Моё": "app", "7 Days!": "app-7-days", "a--b": "a-b", strings.Repeat("x", 90): strings.Repeat("x", 20)} {
		if got := MakeID(title, func(s string) bool { return taken[s] }); got != want || !ValidID(got) {
			t.Errorf("%s: %s", title, got)
		}
	}
	for in, want := range map[string]string{"nginx": "docker.io/library/nginx:latest", "a/b:1": "docker.io/a/b:1", "ghcr.io/a/b": "ghcr.io/a/b:latest",
		"docker.io/nginx": "docker.io/library/nginx:latest", "host:5000/x": "host:5000/x:latest"} {
		if got := FullImage(in); got != want {
			t.Errorf("%s: %s", in, got)
		}
	}
}

func TestKeepAndHide(t *testing.T) {
	old := good()
	old.Services[0].Digest = "sha256:1"
	old.Services[0].Env = []Env{{Name: "P", Value: "x", Secret: true}, {Name: "Q", Value: "y"}}
	a := old.Hide()
	if a.Services[0].Env[0].Value != "" || old.Services[0].Env[0].Value != "x" {
		t.Fatal(a, old)
	}
	a.Keep(old)
	if a.Services[0].Env[0].Value != "x" || a.Services[0].Digest != "sha256:1" {
		t.Error(a)
	}
	a.Services[0].Image = "nginx:2"
	if a.Keep(old); a.Services[0].Digest != "" {
		t.Error("the digest of another image")
	}
}

func sscan(s string, a, b, n *int) (int, error) {
	return fmt.Sscanf(strings.TrimPrefix(s, "@"), "%d-%d-%d", a, b, n)
}

func TestChooseAtTheInstallation(t *testing.T) {
	e, _ := Find("qbittorrent")
	if m := e.Folders["downloads"].Mounts; len(m) != 1 || m[0] != (FolderMount{Service: "main", Target: "/downloads"}) {
		t.Errorf("the place of the folder: %+v", m)
	}
	c, err := e.Make(map[string]string{"downloads": "/var/srv/media/tank/new"}, 990)
	if err != nil {
		t.Fatal(err)
	}
	c.App.Choose(8100, 1<<30)
	s := c.App.Services[0]
	i := slices.IndexFunc(s.Env, func(e Env) bool { return e.Name == "WEBUI_PORT" })
	if c.App.Web.Port != 8100 || s.Ports[0].Host != 8100 || s.Ports[0].Container != 8100 || s.Env[i].Value != "8100" || s.Memory != 1<<30 {
		t.Errorf("%+v %+v", c.App.Web, s)
	}
	e, _ = Find("immich")
	c, _ = e.Make(nil, 990)
	c.App.Choose(0, 2<<30)
	if c.App.Web.Port != 2283 {
		t.Errorf("the port moved by itself: %+v", c.App.Web)
	}
	for _, s := range c.App.Services {
		if (s.Memory == 2<<30) != (s.Name == "server") {
			t.Errorf("%s: %d", s.Name, s.Memory)
		}
	}
}

func TestAdviceOfAFile(t *testing.T) {
	c := compose(t, `
services:
  web:
    image: nginx
    ports: ["443:80", "8080:80"]
    volumes:
      - /var/srv/media/tank/films:/films
      - /var/srv/users/anna:/home
`, nil)
	var got []string
	for _, p := range c.Advice(testRoots) {
		got = append(got, p.Where+" "+p.Code)
	}
	if want := []string{"services.web.ports.0 port_system", "services.web.mounts.1 folder_closed"}; !slices.Equal(got, want) {
		t.Errorf("%q", got)
	}
}
