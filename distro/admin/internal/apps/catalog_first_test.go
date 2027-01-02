// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"slices"
	"strings"
	"testing"
)

// made of a catalog entry: the app and the variables of one service.
func made(t *testing.T, id, service string) (Entry, App, map[string]string) {
	t.Helper()
	e, err := Find(id)
	if err != nil {
		t.Fatal(err)
	}
	c, err := e.Make(nil, 990)
	if err != nil {
		t.Fatal(err)
	}
	i := slices.IndexFunc(c.App.Services, func(s Service) bool { return s.Name == service })
	if i < 0 {
		t.Fatalf("%s has no service %s", id, service)
	}
	env := map[string]string{}
	for _, v := range c.App.Services[i].Env {
		env[v.Name] = v.Value
	}
	return e, c.App, env
}

// BUG-881: it refused every address but the one of the first visit. The image
// takes the list only when it installs itself, which needs a name and a
// password.
func TestNextcloudOpensAtEveryAddress(t *testing.T) {
	e, a, web := made(t, "nextcloud", "web")
	if web["NEXTCLOUD_TRUSTED_DOMAINS"] != "*" || web["NEXTCLOUD_ADMIN_USER"] == "" || len(web["NEXTCLOUD_ADMIN_PASSWORD"]) < 20 {
		t.Errorf("it waits for the first visitor and trusts only that address: %v", web)
	}
	if web["MYSQL_PASSWORD"] == "" || web["NEXTCLOUD_ADMIN_PASSWORD"] == web["MYSQL_PASSWORD"] {
		t.Error("the password of the person is the one of the database")
	}
	_, _, tasks := made(t, "nextcloud", "tasks")
	if tasks["MYSQL_HOST"] != "database" || tasks["NEXTCLOUD_ADMIN_PASSWORD"] != "" {
		t.Errorf("tasks: %v", tasks)
	}
	for _, s := range a.Services {
		for _, v := range s.Env {
			if v.Name == "NEXTCLOUD_ADMIN_PASSWORD" && !v.Secret {
				t.Error("the password is shown to everybody")
			}
		}
	}
	for _, l := range []string{"en", "ru", "uk"} {
		if !strings.Contains(e.First[l], web["NEXTCLOUD_ADMIN_USER"]) || !strings.Contains(e.First[l], "NEXTCLOUD_ADMIN_PASSWORD") {
			t.Errorf("%s: nobody says how to sign in: %q", l, e.First[l])
		}
	}
}

// BUG-883: without packages at every start, and it starts without the internet.
func TestPaperlessReadsRussianAndUkrainian(t *testing.T) {
	_, a, web := made(t, "paperless", "web")
	s := a.Services[slices.IndexFunc(a.Services, func(s Service) bool { return s.Name == "web" })]
	start := strings.Join(s.Entrypoint, " ")
	for _, l := range []string{"rus", "ukr", "eng"} {
		if !slices.Contains(strings.Split(web["PAPERLESS_OCR_LANGUAGE"], "+"), l) {
			t.Errorf("%s is not read: %q", l, web["PAPERLESS_OCR_LANGUAGE"])
		}
	}
	if web["PAPERLESS_OCR_LANGUAGES"] != "" {
		t.Error("packages are installed at every start")
	}
	if !strings.Contains(start, "get rus ") || !strings.Contains(start, "get ukr ") || !strings.HasSuffix(start, "exec /init") {
		t.Errorf("the languages do not come: %q", start)
	}
	if !slices.ContainsFunc(s.Mounts, func(m Mount) bool { return m.Data != "" && m.Target == "/languages" }) {
		t.Error("the languages are not kept")
	}
}

// BUG-884: Immich shows a folder only after a person has named it there.
func TestImmichSaysWhereThePhotosAre(t *testing.T) {
	e, _, _ := made(t, "immich", "server")
	at := e.Folders["photos"].Mounts[0].Target
	for _, l := range []string{"en", "ru", "uk"} {
		if !strings.Contains(e.First[l], at) || !strings.Contains(e.Folders["photos"].About[l], at) {
			t.Errorf("%s: no word about %s", l, at)
		}
	}
}
