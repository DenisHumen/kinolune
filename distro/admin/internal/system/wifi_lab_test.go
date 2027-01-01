// SPDX-License-Identifier: MPL-2.0

package system

import (
	"context"
	"errors"
	"os"
	"slices"
	"testing"
	"time"
)

// TestWifiLab joins virtual Wi-Fi networks with the real NetworkManager
// (DIST-071). Only distro/admin/tests/wifi-vm.sh runs it, in a throwaway VM:
// KINOLUNE_WIFI_LAB is "cable" while the VM has another way out, "alone" when
// Wi-Fi is the only one.
func TestWifiLab(t *testing.T) {
	part := os.Getenv("KINOLUNE_WIFI_LAB")
	if part == "" {
		t.Skip("KINOLUNE_WIFI_LAB is not set")
	}
	bus, err := SystemBus()
	if err != nil {
		t.Fatal(err)
	}
	nm := &NetworkManager{Bus: bus}
	l := wifiLab{t, nm}
	switch part {
	case "cable":
		l.cable()
	case "alone":
		l.alone()
	default:
		t.Fatal(part)
	}
}

const labPassword = "kinolune-test-123" // of the access points in wifi-vm.sh

type wifiLab struct {
	*testing.T
	nm *NetworkManager
}

func (l wifiLab) look(scan bool) WifiState {
	l.Helper()
	st, err := l.nm.Wifi(context.Background(), scan)
	if err != nil {
		l.Fatal(err)
	}
	return st
}

func (l wifiLab) net(ssid string) WifiNetwork {
	l.Helper()
	for range 10 {
		st := l.look(true)
		if i := slices.IndexFunc(st.Networks, func(w WifiNetwork) bool { return w.SSID == ssid }); i >= 0 {
			return st.Networks[i]
		}
		time.Sleep(2 * time.Second)
	}
	l.Fatalf("%s is not in the air: %+v", ssid, l.look(false))
	return WifiNetwork{}
}

// join waits for the end of the trial, or for the question to the person.
func (l wifiLab) join(r WifiRequest) WifiTrial {
	l.Helper()
	began := time.Now()
	if _, err := l.nm.ConnectWifi(context.Background(), r); err != nil {
		l.Fatal(err)
	}
	return l.until(began, WifiConnecting)
}

func (l wifiLab) until(began time.Time, leaves string) WifiTrial {
	l.Helper()
	for time.Since(began) < 100*time.Second {
		if w := l.nm.WifiTrial(); w == nil {
			l.Fatal("the trial is forgotten")
		} else if w.State != leaves {
			l.Logf("%+v after %s", *w, time.Since(began).Round(100*time.Millisecond))
			return *w
		}
		time.Sleep(100 * time.Millisecond)
	}
	l.Fatalf("no end: %+v", l.nm.WifiTrial())
	return WifiTrial{}
}

func (l wifiLab) refused(r WifiRequest, code string) {
	l.Helper()
	_, err := l.nm.ConnectWifi(context.Background(), r)
	var c *CodeError
	if !errors.As(err, &c) || c.Code != code {
		l.Errorf("not %s: %v", code, err)
	}
}

func (l wifiLab) want(got WifiTrial, state, why string) {
	l.Helper()
	if got.State != state || got.Why != why {
		l.Errorf("want %s %q: %+v", state, why, got)
	}
	if state == WifiKept && got.Address == "" {
		l.Errorf("no address: %+v", got)
	}
}

// active is the name of the network in use; it may take a while to return.
func (l wifiLab) active(ssid string) {
	l.Helper()
	var st WifiState
	for range 40 {
		st = l.look(false)
		if i := slices.IndexFunc(st.Networks, func(w WifiNetwork) bool { return w.Active }); i >= 0 && st.Networks[i].SSID == ssid {
			return
		}
		time.Sleep(time.Second)
	}
	l.Errorf("%s is not the network in use: %+v", ssid, st)
}

func (l wifiLab) saved(names ...string) {
	l.Helper()
	var got []string
	for _, s := range l.look(false).Saved {
		got = append(got, s.SSID)
	}
	slices.Sort(got)
	slices.Sort(names)
	if !slices.Equal(got, names) {
		l.Errorf("saved %q, want %q", got, names)
	}
}

func (l wifiLab) cable() {
	for ssid, kind := range map[string]string{"kn-wpa2": "password", "kn-open": "open", "kn-sae": "password", "kn-silent": "open", "kn-office": "enterprise"} {
		if w := l.net(ssid); w.Security != kind || w.Strength < 1 || !slices.Equal(w.Bands, []string{"2.4"}) || w.Active || w.Saved != "" {
			l.Errorf("%+v, want %s", w, kind)
		}
	}
	l.refused(WifiRequest{ID: l.net("kn-office").ID, Password: labPassword}, "wifi_unsupported")
	l.refused(WifiRequest{ID: l.net("kn-wpa2").ID}, "password_required")

	wpa := l.net("kn-wpa2").ID
	w := l.join(WifiRequest{ID: wpa, Password: "wrong-password-1"})
	l.want(w, WifiFailed, "password")
	l.saved()
	w = l.join(WifiRequest{ID: l.net("kn-sae").ID, Password: "wrong-password-1"})
	l.want(w, WifiFailed, "password")
	l.saved()

	// With a cable nobody has to confirm.
	w = l.join(WifiRequest{ID: wpa, Password: labPassword})
	l.want(w, WifiKept, "")
	if w.Confirm {
		l.Error("asks although there is a cable")
	}
	l.active("kn-wpa2")
	l.saved("kn-wpa2")
	l.want(l.join(WifiRequest{ID: l.net("kn-sae").ID, Password: labPassword}), WifiKept, "")
	l.want(l.join(WifiRequest{SSID: "kn-hidden", Password: labPassword}), WifiKept, "")
	l.active("kn-hidden")
	l.want(l.join(WifiRequest{SSID: "kn-nowhere", Password: labPassword}), WifiFailed, "not_found")
	l.active("kn-hidden")
	l.want(l.join(WifiRequest{ID: l.net("kn-silent").ID}), WifiFailed, "no_address")
	l.active("kn-hidden")
	// A known network needs no password, and a wrong new one does not harm it.
	l.want(l.join(WifiRequest{ID: wpa, Password: "wrong-password-2"}), WifiFailed, "password")
	l.saved("kn-hidden", "kn-sae", "kn-wpa2")
	l.want(l.join(WifiRequest{ID: wpa}), WifiKept, "")
	l.saved("kn-hidden", "kn-sae", "kn-wpa2")
	for _, s := range l.look(false).Saved {
		if s.SSID != "kn-wpa2" {
			if err := l.nm.ForgetWifi(context.Background(), s.UUID); err != nil {
				l.Error(s.SSID, err)
			}
		}
	}
	l.saved("kn-wpa2")
}

func (l wifiLab) alone() {
	ctx := context.Background()
	l.active("kn-wpa2")
	var c *CodeError
	if err := l.nm.ForgetWifi(ctx, l.look(false).Saved[0].UUID); !errors.As(err, &c) || c.Code != "wifi_only_way" {
		l.Error("the only way out may be forgotten:", err)
	}
	check, err := l.nm.CheckNetwork(ctx, func(context.Context) (bool, int, error) { return false, 0, nil })
	if err != nil || check.Broken != "internet" || check.Steps[0].Kind != "wifi" {
		l.Errorf("%+v %v", check, err) // the router answers, there is nothing behind it
	}

	// Nobody confirms: the old network comes back by itself.
	l.nm.AddressTTL = 20 * time.Second
	open := WifiRequest{ID: l.net("kn-open").ID}
	w := l.join(open)
	if w.State != WifiWaiting || !w.Confirm || w.Address == "" || w.ExpiresIn < 15 {
		l.Errorf("%+v", w)
	}
	l.refused(open, "address_pending")
	l.want(l.until(time.Now(), WifiWaiting), WifiReturned, "")
	l.active("kn-wpa2")
	l.saved("kn-wpa2")

	// The person takes it back.
	if w = l.join(open); w.State != WifiWaiting {
		l.Errorf("%+v", w)
	}
	if _, err := l.nm.RevertWifi(ctx); err != nil {
		l.Error(err)
	}
	l.active("kn-wpa2")
	l.saved("kn-wpa2")

	// And confirms; then alpha-admin dies during the next trial, which
	// NetworkManager ends without it (wifi-vm.sh looks after that).
	if w = l.join(open); w.State != WifiWaiting {
		l.Errorf("%+v", w)
	}
	if _, err := l.nm.KeepWifi(ctx); err != nil {
		l.Error(err)
	}
	time.Sleep(22 * time.Second)
	l.active("kn-open")
	l.saved("kn-open", "kn-wpa2")
	if w = l.join(WifiRequest{ID: l.net("kn-wpa2").ID}); w.State != WifiWaiting {
		l.Errorf("%+v", w)
	}
}
