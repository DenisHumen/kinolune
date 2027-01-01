// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestMachine(t *testing.T) {
	h, run, _ := newHelper(t)
	dir := t.TempDir()
	h.Paths.Hostname, h.Paths.Install = filepath.Join(dir, "hostname"), filepath.Join(dir, "install.json")
	must(t, os.WriteFile(h.Paths.Hostname, []byte("kinolune\n"), 0o644))
	must(t, os.WriteFile(h.Paths.Install, []byte(`{"install_id":"x","language":"ru","hostname":"kinolune","data_pool":{"name":"data"}}`), 0o644))
	run.out["timedatectl show"] = "Timezone=Europe/Kyiv\nNTP=yes\nNTPSynchronized=no\n"
	do := func(m *Machine) (*Machine, error) {
		run.calls = nil
		op := OpMachine
		if m != nil {
			op = OpMachineSet
		}
		r, err := h.Handle(t.Context(), Request{Op: op, Machine: m})
		return r.Machine, err
	}
	called := func(s string) bool {
		return slices.ContainsFunc(run.argvs(), func(c string) bool { return strings.Contains(c, s) })
	}
	if m, err := do(nil); err != nil || m.Hostname != "kinolune" || m.Language != "ru" || m.Timezone != "Europe/Kyiv" || !*m.NetworkTime || m.Synced {
		t.Fatalf("%+v %v", m, err)
	}
	for _, bad := range []Machine{{Hostname: "-x"}, {Hostname: "a.b"}, {Hostname: "Имя"}, {Hostname: "localhost"}, {Timezone: "../../etc/passwd"}, {Timezone: "Local"}, {Timezone: "--help"}, {Language: "de"}} {
		if _, err := do(&bad); code(err) != CodeBadRequest || len(run.calls) != 0 {
			t.Errorf("%+v: %v %v", bad, err, run.calls)
		}
	}
	off := false
	if _, err := do(&Machine{Hostname: "attic", Timezone: "America/New_York", Language: "uk", NetworkTime: &off}); err != nil {
		t.Fatal(err)
	}
	for _, c := range []string{"timedatectl set-timezone America/New_York", "timedatectl set-ntp false", "hostnamectl hostname attic", "systemctl try-restart avahi-daemon.service"} {
		if !called(c) {
			t.Errorf("no %q in %v", c, run.calls)
		}
	}
	b, _ := os.ReadFile(h.Paths.Install)
	for _, s := range []string{`"install_id": "x"`, `"language": "uk"`, `"hostname": "attic"`, `"name": "data"`} {
		if !strings.Contains(string(b), s) {
			t.Errorf("no %s in %s", s, b)
		}
	}
	// The same again restarts nothing.
	must(t, os.WriteFile(h.Paths.Hostname, []byte("attic\n"), 0o644))
	if _, err := do(&Machine{Hostname: "attic", Timezone: "Europe/Kyiv"}); err != nil || called("hostnamectl") || called("try-restart") || called("set-timezone") {
		t.Errorf("%v %v", err, run.calls)
	}
}
