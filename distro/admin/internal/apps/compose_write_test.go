// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"reflect"
	"strings"
	"testing"
)

const written = `# My notes, kept for years
name: notes

x-common: &common
  restart: unless-stopped

services:
  web: # the page
    <<: *common
    image: docker.io/library/nginx:1.29 # not newer, the theme breaks
    container_name: notes
    ports:
      # for the family
      - "8080:80"
      - "9000-9002:9000-9002"
    environment:
      # Kyiv
      TZ: Europe/Kyiv
      PASSWORD: p#w$$1

      LEVEL: "3"
    volumes:
      - ./data:/data   # the notes
      - /etc/localtime:/etc/localtime:ro
      - /mnt/old/Films:/films:ro
    deploy:
      resources:
        limits:
          memory: 512M
          cpus: "1.5"
    labels:
      - traefik.enable=true

  db:
    image: docker.io/library/postgres:18
    environment:
    - POSTGRES_PASSWORD=x
    - POSTGRES_DB=notes   # do not rename

# the end
`

func TestWriteComposeKeepsTheRest(t *testing.T) {
	c, err := ParseCompose([]byte(written), nil)
	if err != nil {
		t.Fatal(err)
	}
	a := c.App
	if out, whole := WriteCompose([]byte(written), a); !whole || string(out) != written {
		t.Fatalf("nothing was changed: %v\n%s", whole, out)
	}
	web, db := &a.Services[0], &a.Services[1]
	web.Image = "docker.io/library/nginx:1.30"
	web.Ports[0].Host = 8099
	web.Env[0].Value = "true"
	web.Env = append(web.Env, Env{Name: "COST", Value: "5 $HOME: #1"})
	web.Mounts[1].Folder = "/var/srv/media/tank/Films"
	web.Memory = 2 << 30
	web.GPU = true
	db.Env[0].Value = ""
	db.Env[0].Secret = true
	a.Services = append(a.Services, Service{Name: "cache", Image: "docker.io/valkey/valkey:9", After: []Needs{{Name: "db"}}})
	out, whole := WriteCompose([]byte(written), a)
	if !whole {
		t.Fatalf("written anew:\n%s", out)
	}
	want := written
	for _, r := range [][2]string{
		{"nginx:1.29 #", "nginx:1.30 #"}, {`"8080:80"`, `"8099:80"`}, {"TZ: Europe/Kyiv", `TZ: "true"`},
		{"      LEVEL: \"3\"\n", "      LEVEL: \"3\"\n      COST: \"5 $$HOME: #1\"\n"},
		{"/mnt/old/Films:/films:ro", "/var/srv/media/tank/Films:/films:ro"}, {"memory: 512M", "memory: 2g"},
		{"      - traefik.enable=true\n", "      - traefik.enable=true\n    devices:\n      - /dev/dri\n"},
		{"POSTGRES_PASSWORD=x", "POSTGRES_PASSWORD=" + keptSecret},
		{"   # do not rename\n", "   # do not rename\n\n  cache:\n    image: docker.io/valkey/valkey:9\n    depends_on:\n      db:\n        condition: service_started\n"},
	} {
		if !strings.Contains(want, r[0]) {
			t.Fatal(r[0])
		}
		want = strings.Replace(want, r[0], r[1], 1)
	}
	if string(out) != want {
		t.Fatalf("got:\n%s", out)
	}
	// Entries and services that are gone.
	a.Services = a.Services[:1]
	a.Services[0].Ports = a.Services[0].Ports[1:]
	a.Services[0].Health = &Health{Test: []string{"curl $X"}, Shell: true, Interval: 30}
	out, whole = WriteCompose(out, a)
	if s := string(out); !whole || strings.Contains(s, "db:") || strings.Contains(s, "8099") || !strings.Contains(s, "# for the family") || !strings.Contains(s, "# the end") {
		t.Fatalf("%v\n%s", whole, s)
	}
}

// Every app of the catalog survives the way into a text and back.
func TestWriteComposeRoundTrip(t *testing.T) {
	all, err := Catalog()
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range all {
		folders := map[string]string{}
		for n := range e.Folders {
			folders[n] = "/var/srv/media/tank/" + n
		}
		c, err := e.Make(folders, 0)
		if err != nil {
			t.Fatal(err)
		}
		for _, a := range []App{c.App, c.App.Hide()} {
			text, _ := WriteCompose(nil, a)
			if !sameServices(text, a) {
				back, err := ParseCompose(text, nil)
				t.Errorf("%s: %v\n%s\n%+v\n%+v", e.ID, err, text, back.App.Services, a.Services)
			}
		}
	}
}

// Files that cannot be changed line by line are written anew, never wrong.
func TestWriteComposeOddFiles(t *testing.T) {
	for _, text := range []string{
		"services: {web: {image: a/b:1}}\n",
		"services:\n  web: {image: a/b:1}\n",
		"x-a: &a\n  image: a/b:1\nservices:\n  web: *a\n",
		"services:\n  web:\n    image: a/b:1\n    ports: [\"80:80\", \"81:81\"]\n",
		"services:\n  web:\n    image: a/b:1\n    command: |\n      sh -c 'x\n      # no comment\n      y'\n",
		"services:\n  web:\n    image: >-\n      a/b:1\n    environment: &e {A: b}\n  two:\n    image: a/b:1\n    environment: *e\n",
		"services:\r\n  web:\r\n    image: a/b:1\r\n",
	} {
		c, err := ParseCompose([]byte(text), nil)
		if err != nil {
			t.Fatal(err)
		}
		a := c.App
		s := &a.Services[0]
		s.Image, s.Command, s.Env = "a/b:2", []string{"sh", "-c", "a \"b\" $c\n"}, []Env{{Name: "A", Value: "no"}, {Name: "B", Value: ""}}
		s.Ports = []Port{{Host: 82, Container: 82, Proto: "udp"}}
		out, _ := WriteCompose([]byte(text), a)
		if !sameServices(out, a) {
			t.Errorf("%s\n->\n%s", text, out)
		}
	}
}

func FuzzWriteCompose(f *testing.F) {
	f.Add(written, "v", 8080)
	f.Add("services: {a: {image: b}}", "x: #", 1)
	f.Fuzz(func(t *testing.T, text, value string, port int) {
		c, err := ParseCompose([]byte(text), nil)
		if err != nil || len(c.Problems) > 0 || len(c.App.Services) == 0 {
			return
		}
		a := c.App
		names := map[string]bool{}
		for _, s := range a.Services {
			if names[s.Name] {
				return
			}
			names[s.Name] = true
		}
		a.Services[0].Env = append(a.Services[0].Env, Env{Name: "ADDED", Value: strings.ToValidUTF8(value, "")})
		if port > 0 && port < 65536 {
			a.Services[0].Ports = append(a.Services[0].Ports, Port{Host: port, Container: port})
		}
		if out, whole := WriteCompose([]byte(text), a); whole && !sameServices(out, a) {
			t.Fatalf("%q", out)
		}
	})
}

func TestBytesOf(t *testing.T) {
	got := []string{bytesOf(0), bytesOf(1), bytesOf(512 << 20), bytesOf(3 << 29), bytesOf(1 << 41)}
	if !reflect.DeepEqual(got, []string{"", "1b", "512m", "1536m", "2t"}) {
		t.Fatal(got)
	}
}

// The text beside an app has no password of it, wherever it stood.
func TestMasked(t *testing.T) {
	src := `# mine, the old password was hunter22
services:
  web:
    image: x # keep
    environment:
      DATABASE_URL: postgres://u:${DB_PASSWORD}@db/x
      API_KEY: abcdef
    command: redis-server --requirepass r3d1s-pw
    labels: [a.b=c]
`
	c, err := ParseCompose([]byte(src), map[string]string{"DB_PASSWORD": "s3cret-pw"})
	if err != nil {
		t.Fatal(err)
	}
	a := c.App
	out := a.Masked(src)
	if strings.Contains(out, "abcdef") || strings.Contains(out, "s3cret") || !strings.Contains(out, "# keep") || !strings.Contains(out, "a.b=c") {
		t.Errorf("%s", out)
	}
	// What comes back from it still has them.
	again, err := ParseCompose([]byte(out), nil)
	if err != nil {
		t.Fatal(err)
	}
	if b := again.App; b.Keep(a) || b.Services[0].Env[1].Value != "abcdef" || b.Services[0].Env[0].Value != "postgres://u:s3cret-pw@db/x" {
		t.Errorf("%+v", b)
	}
	if out := a.Masked(strings.Replace(src, "hunter22", "abcdef", 1)); out != "" {
		t.Errorf("a password in a comment: %s", out)
	}
}
