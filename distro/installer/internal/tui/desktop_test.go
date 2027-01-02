// SPDX-License-Identifier: MPL-2.0

package tui

import (
	"reflect"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
)

func desktopHarness(t *testing.T, tpm bool, opt Options) *harness {
	opt.Edition = answers.EditionDesktop
	h := newHarness(t, "04-qemu-ci", opt)
	h.env.tpm, h.m.tpm = tpm, tpm
	return h
}

// The whole Desktop installation: no question about a server, one about what
// opens at the start.
func TestDesktopScreens(t *testing.T) {
	h := desktopHarness(t, true, Options{})
	h.golden("desktop-uk-01-language")
	h.keys("enter")
	h.golden("desktop-uk-02-disk")
	h.keys("enter")
	h.want(scrLayout)
	h.golden("desktop-uk-03-encryption")
	h.keys("space", "enter")
	h.want(scrHost)
	h.golden("desktop-uk-04-host")
	h.keys("enter")
	h.want(scrUser)
	h.golden("desktop-uk-05-user")
	h.keys("=olena", "down", "=Olena", "down", "=password1", "down", "=password1", "enter")
	h.want(scrDesk)
	h.focused("start")
	h.golden("desktop-uk-06-start")
	h.keys("right", "down", "right", "down", "right")
	h.keys("enter")
	h.want(scrNet)
	h.keys("esc")
	h.want(scrDesk)
	h.keys("enter")
	h.want(scrNet)
	h.golden("desktop-uk-07-network")
	h.keys("enter", "enter")
	h.want(scrSummary)
	h.golden("desktop-uk-08-summary")
	h.keys("=nvme0n1", "enter")
	h.want(scrDone)
	h.golden("desktop-uk-09-done")
	if len(h.env.installed) != 1 {
		t.Fatalf("installed %d times", len(h.env.installed))
	}
	a := h.env.installed[0]
	if a.Edition != "desktop" || a.Start != "desktop" || a.Keyboard != "us,ru" || a.Timezone != "Europe/Riga" ||
		a.User.Name != "olena" || a.Hostname != "kinolune-tv" || a.Disk.DataPartition || !a.Disk.Encrypt ||
		a.Image.Target != "ghcr.io/denishumen/alpha-os-desktop:stable" {
		t.Errorf("%+v", a)
	}
	if err := a.Validate(); err != nil {
		t.Error(err)
	}
	// The file for a repeat is one the same medium takes.
	data, _ := AnswerFile(a, "$y$j9T$7nVyZ3WBHdkfQ8WaD9Xgd.$Dn3Cl9mI6/ybf8z7FNnUW2ePrCVc6kB8BDu7Rbq3wf4")
	again, err := answers.LoadFor(strings.NewReader(string(data)), answers.EditionDesktop)
	if err != nil || again.Start != a.Start || again.Timezone != a.Timezone {
		t.Errorf("%+v %v", again, err)
	}
}

// Without a TPM there is nothing to ask about the disk: the summary says why.
func TestDesktopWithoutTPM(t *testing.T) {
	for _, l := range Languages {
		h := desktopHarness(t, false, Options{Lang: l.Code})
		h.keys("enter", "enter")
		h.want(scrHost)
		if v := h.m.View(); !strings.Contains(v, tr(langIndex(l.Code), "step", 3, 7)) {
			t.Errorf("%s: wrong step:\n%s", l.Code, v)
		}
		h.keys("esc")
		h.want(scrDisk)
		h.keys("enter", "enter", "=olena", "down", "down", "=password1", "down", "=password1", "enter")
		h.want(scrDesk)
		h.golden("desktop-" + l.Code + "-start-default")
		h.keys("enter", "enter", "enter", "enter", "enter")
		h.want(scrSummary)
		h.golden("desktop-" + l.Code + "-summary-notpm")
		h.keys("esc")
		h.want(scrNet)
	}
}

// The suggestions follow the language, what the person chose does not.
func TestDesktopSuggestions(t *testing.T) {
	h := desktopHarness(t, false, Options{Lang: "en"})
	get := func() []string {
		a := h.m.buildAnswers()
		return []string{a.Start, a.Keyboard, a.Timezone}
	}
	if got := get(); !reflect.DeepEqual(got, []string{"tv", "us", "UTC"}) {
		t.Errorf("en: %v", got)
	}
	setLang := func(code string) { h.m.lang = langIndex(code); h.m.buildForms() }
	setLang("uk")
	if got := get(); !reflect.DeepEqual(got, []string{"tv", "us,ua", "Europe/Kyiv"}) {
		t.Errorf("uk: %v", got)
	}
	h.m.forms[scrDesk].Get("keyboard").Sel = 4 // us,de
	h.m.forms[scrDesk].Get("start").Sel = 1
	setLang("ru")
	if got := get(); !reflect.DeepEqual(got, []string{"desktop", "us,de", "Europe/Kyiv"}) {
		t.Errorf("ru after a choice: %v", got)
	}

	base := &answers.Answers{Edition: "desktop", Start: "desktop", Keyboard: "us,cz", Timezone: "Asia/Hovd"}
	h = desktopHarness(t, false, Options{Lang: "uk", Base: base})
	if got := get(); !reflect.DeepEqual(got, []string{"desktop", "us,cz", "Asia/Hovd"}) {
		t.Errorf("an answer file: %v", got)
	}
}

func TestEditionTexts(t *testing.T) {
	for k := range texts {
		if base, ok := strings.CutSuffix(k, desktopSuffix); ok {
			if _, there := texts[base]; !there {
				t.Errorf("%s replaces nothing", k)
			}
		}
	}
	for _, l := range Languages {
		server, desktop := Texts(l.Code, answers.EditionServer), Texts(l.Code, answers.EditionDesktop)
		if len(server) != len(desktop) || server["user.title"] == desktop["user.title"] {
			t.Errorf("%s: %d and %d texts", l.Code, len(server), len(desktop))
		}
	}
}
