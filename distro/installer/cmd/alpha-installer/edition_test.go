// SPDX-License-Identifier: MPL-2.0

package main

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
)

func TestMediumEdition(t *testing.T) {
	p := filepath.Join(t.TempDir(), "version")
	if got := mediumEdition(p); got != answers.EditionServer {
		t.Errorf("no file: %q", got)
	}
	for body, want := range map[string]string{
		"ALPHA_OS_VERSION=0.1.0\n":                          answers.EditionServer,
		"ALPHA_OS_VERSION=0.1.0\nALPHA_EDITION=desktop\n":   answers.EditionDesktop,
		"ALPHA_EDITION=server\nALPHA_OS_VERSION=0.1.0-rc\n": answers.EditionServer,
	} {
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
		if got := mediumEdition(p); got != want {
			t.Errorf("%q: %q", body, got)
		}
	}
}

func TestEditionOfMedium(t *testing.T) {
	run := func(medium, body string, args ...string) (string, error) {
		e := testEnv(t, true, false)
		e.edition = medium
		var out bytes.Buffer
		err := runInstall(context.Background(), append([]string{"--answers", writeAnswers(t, body)}, args...), nil, &out, &out, e)
		return out.String(), err
	}
	out, err := run("desktop", nvme, "--dry-run")
	if err != nil || !strings.Contains(out, "Kinolune OS Desktop installation plan") || !strings.Contains(out, "alpha-os-desktop:stable") {
		t.Errorf("%v\n%s", err, out)
	}
	if out, err = run("server", nvme, "--dry-run", "--edition", "desktop"); err != nil || !strings.Contains(out, "OS Desktop") {
		t.Errorf("a plan for the other edition: %v\n%s", err, out)
	}
	for name, c := range map[string]struct {
		medium, body, want string
		args               []string
	}{
		"install of another edition": {"server", nvme, `this medium has the edition "server"`, []string{"--yes", "--edition", "desktop"}},
		"answers of another edition": {"desktop", strings.Replace(nvme, `{"version":1`, `{"version":1,"edition":"server"`, 1), `this installer has "desktop"`, []string{"--yes"}},
		"unknown edition":            {"server", nvme, "unknown edition", []string{"--dry-run", "--edition", "phone"}},
		"broken medium":              {"kiosk", nvme, "unknown edition", []string{"--yes"}},
	} {
		if _, err := run(c.medium, c.body, c.args...); err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: %v", name, err)
		}
	}
	if _, err := loadBase(writeAnswers(t, `{"edition":"desktop"}`), "server"); err == nil {
		t.Error("the form starts from answers of another edition")
	}
}
