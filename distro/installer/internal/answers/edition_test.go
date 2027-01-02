// SPDX-License-Identifier: MPL-2.0

package answers

import (
	"os"
	"strings"
	"testing"
	"time"
)

const desktopAnswers = `{"version":1,"edition":"desktop","disk":{"path":"/dev/nvme0n1"},"user":{"name":"olena","password":"correct horse"},"language":"uk"}`

func TestDesktopDefaults(t *testing.T) {
	for _, js := range []string{desktopAnswers, strings.Replace(desktopAnswers, `"edition":"desktop",`, "", 1)} {
		a, err := LoadFor(strings.NewReader(js), EditionDesktop)
		if err != nil {
			t.Fatal(err)
		}
		if !a.Desktop() || a.Hostname != "kinolune-tv" || a.Start != StartTV || a.Keyboard != "us,ua" || a.Timezone != "Europe/Kyiv" ||
			a.Image.Target != "ghcr.io/denishumen/alpha-os-desktop:stable" ||
			a.Image.Source != "containers-storage:ghcr.io/denishumen/alpha-os-desktop:stable" {
			t.Errorf("%+v", a)
		}
	}
	a, err := LoadFor(strings.NewReader(strings.Replace(desktopAnswers, "}}", "}", 1)), EditionServer)
	if err == nil || !strings.Contains(err.Error(), `is for "desktop", this installer has "server"`) {
		t.Errorf("desktop answers on a Server medium: %v %v", a, err)
	}
	if _, err := LoadFor(strings.NewReader(strings.Replace(desktopAnswers, `"desktop"`, `"server"`, 1)), EditionDesktop); err == nil {
		t.Error("server answers on a Desktop medium")
	}
}

func TestDesktopExample(t *testing.T) {
	f, err := os.Open("../../examples/answers-desktop.json")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if a, err := LoadFor(f, EditionDesktop); err != nil || !a.Desktop() {
		t.Errorf("%+v %v", a, err)
	}
}

func TestDesktopRules(t *testing.T) {
	change := func(from, to string) string { return strings.Replace(desktopAnswers, from, to, 1) }
	lang := `"language":"uk"`
	for name, c := range map[string]struct{ js, want string }{
		"data partition": {change(`"/dev/nvme0n1"`, `"/dev/nvme0n1","data_partition":true`), "disk.data_partition"},
		"start":          {change(lang, `"start":"kiosk"`), "start:"},
		"keyboard":       {change(lang, `"keyboard":"us; rm"`), "keyboard:"},
		"timezone":       {change(lang, `"timezone":"Europe/Atlantis"`), "timezone:"},
		"timezone path":  {change(lang, `"timezone":"../../etc/shadow"`), "timezone:"},
		"local timezone": {change(lang, `"timezone":"Local"`), "timezone:"},
		"server updates": {change(lang, `"image":{"target":"ghcr.io/denishumen/alpha-os:stable"}`), "image.target:"},
	} {
		if _, err := LoadFor(strings.NewReader(c.js), EditionDesktop); err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: %v", name, err)
		}
	}
	for _, extra := range []string{`"start":"tv"`, `"keyboard":"us"`, `"timezone":"UTC"`, `"image":{"target":"ghcr.io/denishumen/alpha-os-desktop:stable"}`} {
		js := strings.Replace(change(`"edition":"desktop",`, ""), lang, extra, 1)
		if _, err := LoadFor(strings.NewReader(js), EditionServer); err == nil {
			t.Errorf("Server takes %s", extra)
		}
	}
}

func TestOffered(t *testing.T) {
	for _, z := range append(Timezones, TimezoneOf("uk"), TimezoneOf("en")) {
		if _, err := time.LoadLocation(z); err != nil || !timezoneRe.MatchString(z) {
			t.Errorf("%s: %v", z, err)
		}
	}
	for _, k := range append(Keyboards, KeyboardOf("uk"), KeyboardOf("ru"), KeyboardOf("en")) {
		if !keyboardRe.MatchString(k) || !strings.HasPrefix(k, "us") {
			t.Error(k)
		}
	}
	for l, want := range map[string]string{"uk": "uk_UA.UTF-8", "ru": "ru_RU.UTF-8", "en": "en_US.UTF-8", "en_GB": "en_GB.UTF-8", "xx": "C.UTF-8"} {
		if got := Locale(l); got != want {
			t.Errorf("%s: %s", l, got)
		}
	}
}
