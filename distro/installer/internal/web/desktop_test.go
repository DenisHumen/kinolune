// SPDX-License-Identifier: MPL-2.0

package web

import (
	"io"
	"testing"

	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
)

func TestDesktop(t *testing.T) {
	var got *answers.Answers
	env := &fakeEnv{fixture: "04-qemu-ci", install: func(a *answers.Answers, _ io.Writer) (string, error) {
		got = a
		return hash, nil
	}}
	s := New(env, Options{PIN: "012345", Edition: answers.EditionDesktop})
	c := &client{t: t, h: s.Handler()}
	code, hello := c.do("GET", "/api/hello?lang=uk", nil)
	ok(t, "hello", code, 200, hello)
	if title := hello["texts"].(map[string]any)["user.title"]; hello["desktop"] != true || title != "Ваш обліковий запис" {
		t.Errorf("hello: %v %v", hello["desktop"], title)
	}
	code, out := c.do("POST", "/api/login", map[string]string{"pin": "012345"})
	ok(t, "login", code, 200, out)

	f := form(t, c, "nvme0n1")
	if f["hostname"] != "kinolune-tv" || f["user"] != "" || f["start"] != "tv" || f["keyboard"] != "us,ua" || f["timezone"] != "" || f["data"] != false {
		t.Errorf("defaults: %v", f)
	}
	f["user"], f["start"], f["timezone"] = "olena", "desktop", "Europe/Atlantis"
	code, out = c.do("POST", "/api/install", f)
	if code != 422 || out["errors"].(map[string]any)["desk"] == nil {
		t.Errorf("a time zone that is not there: %d %v", code, out)
	}
	// What Chrome calls the zone of Kyiv.
	_, m := c.do("GET", "/api/machine?lang=uk", nil)
	if now := m["old_zones"].(map[string]any)["Europe/Kiev"]; now != "Europe/Kyiv" {
		t.Errorf("old_zones: %v", now)
	}
	f["timezone"] = "Europe/Warsaw"
	code, out = c.do("POST", "/api/install", f)
	ok(t, "install", code, 202, out)
	st := c.wait(PhaseDone)
	if st["url"] != "" || st["user"] != "olena" || st["start"] != "desktop" {
		t.Errorf("done: %v", st)
	}
	if !got.Desktop() || got.Start != "desktop" || got.Keyboard != "us,ua" || got.Timezone != "Europe/Warsaw" || got.Disk.DataPartition {
		t.Errorf("%+v", got)
	}
}
