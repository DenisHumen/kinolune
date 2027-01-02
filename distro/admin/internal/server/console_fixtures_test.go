// SPDX-License-Identifier: MPL-2.0

package server

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system/fakebus"
)

// consoleFixtures are answers of this server that kinolune-console is tested
// with (distro/console/testdata/api). A changed answer fails here first, then
// the console's test tells whether its screens still understand it.
const consoleFixtures = "../../../console/testdata/api"

// TestConsoleFixtures compares the answers of the demo system with the files;
// ALPHA_ADMIN_FIXTURES=write writes them.
func TestConsoleFixtures(t *testing.T) {
	e := demoEnv(t)
	c := e.admin()
	now := time.Now()
	disk := func() string {
		r := c.do("GET", "/api/v1/storage", nil)
		list, _ := r.body["disks"].([]any)
		if len(list) == 0 {
			t.Fatalf("no free disk in the demo: %s", r.raw)
		}
		return list[0].(map[string]any)["id"].(string)
	}()
	record := func(file string, r resp) {
		t.Helper()
		var v any
		if err := json.Unmarshal([]byte(r.raw), &v); err != nil {
			t.Errorf("%s: %v", file, err)
			return
		}
		var got bytes.Buffer
		enc := json.NewEncoder(&got)
		enc.SetEscapeHTML(false)
		enc.SetIndent("", "  ")
		if err := enc.Encode(steady(v, now)); err != nil {
			t.Fatal(err)
		}
		file = filepath.Join(consoleFixtures, file+".json")
		if os.Getenv("ALPHA_ADMIN_FIXTURES") == "write" {
			if err := os.WriteFile(file, got.Bytes(), 0o644); err != nil {
				t.Fatal(err)
			}
			return
		}
		want, err := os.ReadFile(file)
		if err != nil {
			t.Fatalf("%v (write the files with ALPHA_ADMIN_FIXTURES=write)", err)
		}
		if !bytes.Equal(got.Bytes(), want) {
			t.Errorf("the answer differs from %s (ALPHA_ADMIN_FIXTURES=write to accept, then run the tests of distro/console):\n%s", file, got.String())
		}
	}
	for _, f := range []struct {
		file, method, path string
		body               any
		code               int
	}{
		{"info", "GET", "/info", nil, 200},
		{"session", "GET", "/session", nil, 200},
		{"system", "GET", "/system", nil, 200},
		{"history", "GET", "/system/history", nil, 200},
		{"notices", "GET", "/notices", nil, 200},
		{"storage", "GET", "/storage", nil, 200},
		{"plan", "POST", "/storage/plan", map[string]any{"goal": "max_space", "disks": []string{disk}}, 200},
		{"disks", "GET", "/disks", nil, 200},
		{"sharing", "GET", "/sharing", nil, 200},
		{"services", "GET", "/services", nil, 200},
		{"journal", "GET", "/services/alpha-media.service/journal?lines=200", nil, 200},
		{"network", "GET", "/network", nil, 200},
		{"connections", "GET", "/network/connections", nil, 200},
		{"firewall", "GET", "/firewall", nil, 200},
		{"ssh", "GET", "/ssh", nil, 200},
		{"users", "GET", "/users", nil, 200},
		{"power", "GET", "/power", nil, 200},
		{"update", "GET", "/system/update/status", nil, 200},
		{"confirm", "POST", "/power/reboot", map[string]any{}, 409},
		{"error", "GET", "/services/nope.service", nil, 404},
	} {
		e.srv.Media = nil
		if f.file == "power" || f.file == "confirm" {
			e.srv.Media = mediaSays(t, func() string { return `{"busy":true,"sessions":1,"reason":"playback"}` })
		}
		r := c.do(f.method, "/api/v1"+f.path, f.body)
		if r.code != f.code {
			t.Errorf("%s: %d %s", f.file, r.code, r.raw)
			continue
		}
		record(f.file, r)
	}
	// A new address on trial, and a fixed one after it.
	body := manualAddress("192.168.1.30")
	body["confirm"] = c.do("PUT", "/api/v1/network/connections/"+fakebus.WiredUUID+"/address", body).body["confirm_token"]
	want(t, c.do("PUT", "/api/v1/network/connections/"+fakebus.WiredUUID+"/address", body), 202, "")
	c.waitAddress(t, func(x map[string]any) bool {
		checks, _ := x["checks"].([]any)
		return x["ready"] == true && len(checks) == 2 && !slices.ContainsFunc(checks, func(y any) bool { return y.(map[string]any)["state"] != "ok" })
	})
	record("network-trial", c.do("GET", "/api/v1/network", nil))
	want(t, c.do("POST", "/api/v1/network/address-change/confirm", nil), 200, "")
	// With what an administrator may have added: another address, a bridge.
	e.bus.EditProfile(fakebus.WiredUUID, func(s map[string]map[string]dbus.Variant) {
		list, _ := s["ipv4"]["address-data"].Value().([]map[string]dbus.Variant)
		s["ipv4"]["address-data"] = dbus.MakeVariant(append(slices.Clone(list),
			map[string]dbus.Variant{"address": dbus.MakeVariant("192.168.1.31"), "prefix": dbus.MakeVariant(uint32(24))}))
	})
	e.bus.EditProfile(fakebus.WifiUUID, func(s map[string]map[string]dbus.Variant) {
		s["connection"]["controller"] = dbus.MakeVariant("br0")
	})
	record("connections-fixed", c.do("GET", "/api/v1/network/connections", nil))
	// Media archives (DIST-023): one is whole, one waits, one brings files back.
	if _, err := demoArchives(e).Do(privhelper.Request{Op: privhelper.OpArchiveReplace, Pool: "music", Slot: "d1", Disks: []string{"/dev/sdt"}}); err != nil {
		t.Fatal(err)
	}
	record("storage-archives", c.do("GET", "/api/v1/storage", nil))
}

// steady replaces what differs from run to run: times near now become times
// near a fixed moment, random tokens become words, the load history is cut.
func steady(v any, now time.Time) any {
	base := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	switch x := v.(type) {
	case map[string]any:
		if code, ok := x["code"].(string); ok && x["first"] != nil {
			x["id"] = "id-" + code // of a notice
		}
		for k, y := range x {
			switch k {
			case "csrf_token", "confirm_token":
				x[k] = "token"
			case "expires_in":
				x[k] = 60
			case "points":
				if list, ok := y.([]any); ok && len(list) > 2 {
					x[k] = steady(list[:2], now)
				}
			case "t":
				x[k] = 0
			default:
				x[k] = steady(y, now)
			}
		}
	case []any:
		for i, y := range x {
			x[i] = steady(y, now)
		}
	case string:
		if at, err := time.Parse(time.RFC3339Nano, x); err == nil && at.Sub(now).Abs() < 7*24*time.Hour {
			return base.Add(at.Sub(now).Round(time.Minute)).Format(time.RFC3339)
		}
	}
	return v
}
