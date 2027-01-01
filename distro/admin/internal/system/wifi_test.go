// SPDX-License-Identifier: MPL-2.0

package system

import (
	"context"
	"encoding/hex"
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/system/fakebus"
)

func idOf(ssid string) string { return hex.EncodeToString([]byte(ssid)) }

func wifiEnv(t *testing.T, ttl time.Duration) trialEnv {
	e := newTrial(t, ttl)
	if _, err := e.nm.Wifi(t.Context(), true); err != nil {
		t.Fatal(err)
	}
	return e
}

func (e trialEnv) join(ssid, password string) {
	e.Helper()
	if w, err := e.nm.ConnectWifi(context.Background(), WifiRequest{ID: idOf(ssid), Password: password}); err != nil || w.State != WifiConnecting || w.SSID != ssid {
		e.Fatal(w, err)
	}
}

func (e trialEnv) wifiState(states ...string) *WifiTrial {
	e.Helper()
	end := time.Now().Add(15 * time.Second)
	for time.Now().Before(end) {
		if w := e.nm.WifiTrial(); w != nil && slices.Contains(states, w.State) {
			return w
		}
		time.Sleep(20 * time.Millisecond)
	}
	e.Fatalf("not %v: %+v; calls %v", states, e.nm.WifiTrial(), e.fake.Calls())
	return nil
}

func (e trialEnv) saved() string {
	e.Helper()
	st, err := e.nm.Wifi(context.Background(), false)
	if err != nil {
		e.Fatal(err)
	}
	var out []string
	for _, s := range st.Saved {
		out = append(out, s.SSID)
	}
	return strings.Join(out, " ")
}

func TestWifiList(t *testing.T) {
	e := wifiEnv(t, time.Minute)
	st, err := e.nm.Wifi(t.Context(), false)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, w := range st.Networks {
		got = append(got, fmt.Sprintf("%s %d %v %s %s %t", w.SSID, w.Strength, w.Bands, w.Security, w.key, w.Saved != ""))
	}
	want := []string{"Work 90 [5] enterprise  false", "HomeWiFi 80 [2.4 5] password wpa-psk true", "New6 70 [6] password sae false", "Дача 40 [2.4] open  false", "Silent 30 [2.4] password wpa-psk false"}
	if !slices.Equal(got, want) || st.Device != "wlp2s0" || !st.Enabled || st.Trial != nil {
		t.Errorf("%q %+v", got, st)
	}
}

func TestWifiBesideCable(t *testing.T) {
	e := wifiEnv(t, 20*time.Second)
	// Nothing can be lost: it stays as soon as it works.
	e.join("New6", fakebus.WifiPassword)
	w := e.wifiState(WifiKept)
	if w.Confirm || w.Address != "192.168.7.50" || e.fake.WifiOn() != fakebus.NewWifiUUID || e.saved() != "HomeWiFi New6" {
		t.Errorf("%+v %s", w, e.saved())
	}
	if c := strings.Join(e.fake.Calls(), "\n"); !strings.Contains(c, "Save") || !strings.Contains(c, `"memory"`) || strings.Contains(c, "Rollback") {
		t.Error(c)
	}
	if err := e.nm.ForgetWifi(t.Context(), fakebus.NewWifiUUID); err != nil || e.saved() != "HomeWiFi" {
		t.Error(err, e.saved())
	}
}

func TestWifiNewPassword(t *testing.T) {
	e := wifiEnv(t, 20*time.Second)
	e.join("HomeWiFi", fakebus.WifiPassword)
	e.wifiState(WifiKept)
	// The profile with the old password is gone.
	if st, err := e.nm.Wifi(t.Context(), false); err != nil || len(st.Saved) != 1 || st.Saved[0].UUID != fakebus.NewWifiUUID {
		t.Errorf("%+v %v", st.Saved, err)
	}
}

func TestWifiRefused(t *testing.T) {
	e := wifiEnv(t, 20*time.Second)
	for code, q := range map[string]WifiRequest{
		"bad_request":       {},
		"wifi_not_found":    {ID: idOf("Nobody")},
		"wifi_unsupported":  {ID: idOf("Work"), Password: "12345678"},
		"password_required": {ID: idOf("New6")},
		"password_invalid":  {ID: idOf("Silent"), Password: "short"},
	} {
		if _, err := e.nm.ConnectWifi(t.Context(), q); codeOf(err) != code {
			t.Errorf("%+v: %v, want %s", q, err, code)
		}
	}
	if e.nm.WifiTrial() != nil {
		t.Error("a trial of nothing")
	}
}

func TestWifiFails(t *testing.T) {
	e := wifiEnv(t, 20*time.Second)
	for _, c := range []struct{ ssid, password, why string }{
		{"New6", "wrong password", "password"},
		{"Silent", fakebus.WifiPassword, "no_address"},
	} {
		e.join(c.ssid, c.password)
		time.Sleep(50 * time.Millisecond)
		if w := e.wifiState(WifiFailed, WifiKept); w.Why != c.why {
			t.Errorf("%s: %+v, want %s", c.ssid, w, c.why)
		}
		if e.saved() != "HomeWiFi" || e.fake.WifiOn() != "" {
			t.Error("something is left:", e.saved(), e.fake.WifiOn())
		}
	}
	if _, err := e.nm.ConnectWifi(t.Context(), WifiRequest{SSID: "Hidden away", Password: fakebus.WifiPassword}); err != nil {
		t.Fatal(err)
	}
	if w := e.wifiState(WifiFailed, WifiKept); w.Why != "not_found" {
		t.Errorf("%+v", w)
	}
}

// The server is reached through Wi-Fi alone.
func TestWifiIsTheOnlyWay(t *testing.T) {
	e := wifiEnv(t, 2*time.Second)
	e.fake.UnplugCable()
	if err := e.fake.UseWifi(); err != nil {
		t.Fatal(err)
	}
	if err := e.nm.ForgetWifi(t.Context(), fakebus.WifiUUID); codeOf(err) != "wifi_only_way" {
		t.Error(err)
	}
	// Nobody comes: after the time the old network is back.
	e.join("New6", fakebus.WifiPassword)
	if _, err := e.nm.ChangeAddress(t.Context(), fakebus.WiredUUID, manual("192.168.1.30")); err == nil {
		t.Error("two changes at once")
	}
	if w := e.wifiState(WifiWaiting); !w.Confirm || w.ExpiresIn < 1 || e.fake.WifiOn() != fakebus.NewWifiUUID || e.saved() != "HomeWiFi" {
		t.Errorf("%+v %s", w, e.saved())
	}
	e.wifiState(WifiReturned)
	if e.fake.WifiOn() != fakebus.WifiUUID || e.saved() != "HomeWiFi" {
		t.Error(e.fake.WifiOn(), e.saved())
	}
	if _, err := e.nm.KeepWifi(t.Context()); codeOf(err) != "wifi_not_pending" {
		t.Error(err)
	}
	// Taken back by hand, then kept.
	e.join("New6", fakebus.WifiPassword)
	e.wifiState(WifiWaiting)
	if w, err := e.nm.RevertWifi(t.Context()); err != nil || w.State != WifiReturned || e.fake.WifiOn() != fakebus.WifiUUID {
		t.Error(w, err)
	}
	e.join("New6", fakebus.WifiPassword)
	e.wifiState(WifiWaiting)
	if w, err := e.nm.KeepWifi(t.Context()); err != nil || w.State != WifiKept || e.saved() != "HomeWiFi New6" {
		t.Error(w, err, e.saved())
	}
	// The old one is not the way in any more.
	if err := e.nm.ForgetWifi(t.Context(), fakebus.WifiUUID); err != nil {
		t.Error(err)
	}
}

// NetworkManager restarts in the middle and forgets its checkpoint.
func TestWifiNetworkManagerRestarts(t *testing.T) {
	e := wifiEnv(t, 20*time.Second)
	e.fake.UnplugCable()
	if err := e.fake.UseWifi(); err != nil {
		t.Fatal(err)
	}
	e.join("New6", fakebus.WifiPassword)
	e.wifiState(WifiWaiting)
	e.fake.ForgetCheckpoints()
	e.wifiState(WifiReturned)
	if e.saved() != "HomeWiFi" {
		t.Error("the tried network is left:", e.saved())
	}
}

func TestCheckNetwork(t *testing.T) {
	yes := func(context.Context) (bool, int, error) { return true, 14, nil }
	no := func(context.Context) (bool, int, error) { return false, 0, nil }
	silent := func(what string) func(context.Context, string, string, string) (bool, error) {
		return func(_ context.Context, w, _, _ string) (bool, error) { return w != what, nil }
	}
	const dev = "/org/freedesktop/NetworkManager/Devices/2"
	const ip4 = "/org/freedesktop/NetworkManager/IP4Config/2"
	for name, c := range map[string]struct {
		set    func(*fakebus.Fake)
		reach  string
		probe  Probe
		broken string
		states string
	}{
		"all is well":   {nil, "", yes, "", "ok ok ok ok ok"},
		"no cable":      {func(f *fakebus.Fake) { f.UnplugCable() }, "", yes, "cable", "bad skipped skipped skipped skipped"},
		"no address":    {func(f *fakebus.Fake) { f.SetProp(dev, nmIface+".Device", "State", uint32(70)) }, "", yes, "address", "ok bad skipped skipped skipped"},
		"no router":     {nil, "router", yes, "router", "ok ok bad skipped skipped"},
		"none is set":   {func(f *fakebus.Fake) { f.SetProp(ip4, nmIface+".IP4Config", "Gateway", "") }, "", yes, "router", "ok ok bad skipped skipped"},
		"no internet":   {nil, "names", no, "internet", "ok ok ok bad skipped"},
		"no names":      {nil, "names", yes, "names", "ok ok ok ok bad"},
		"nobody to ask": {nil, "", func(context.Context) (bool, int, error) { return false, 0, context.Canceled }, "", "ok ok ok unknown ok"},
		"a log-in page": {func(f *fakebus.Fake) {
			f.SetProp(nmPath, nmIface, "ConnectivityCheckAvailable", true)
			f.SetProp(nmPath, nmIface, "ConnectivityCheckEnabled", true)
			f.SetProp(nmPath, nmIface, "Connectivity", uint32(2))
		}, "", yes, "internet", "ok ok ok bad skipped"},
	} {
		t.Run(name, func(t *testing.T) {
			e := newTrial(t, time.Minute)
			if c.reach != "" {
				e.nm.Reach = silent(c.reach)
			}
			if c.set != nil {
				c.set(e.fake)
			}
			got, err := e.nm.CheckNetwork(t.Context(), c.probe)
			if err != nil {
				t.Fatal(err)
			}
			var states []string
			for _, s := range got.Steps {
				states = append(states, s.State)
			}
			if got.Broken != c.broken || strings.Join(states, " ") != c.states {
				t.Errorf("%+v", got)
			}
		})
	}
}
