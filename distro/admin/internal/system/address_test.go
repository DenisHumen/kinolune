// SPDX-License-Identifier: MPL-2.0

package system

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/system/fakebus"
)

func manual(addr string) AddressSettings {
	return AddressSettings{IPv4: IPv4Settings{Method: "manual", Address: addr, Prefix: 24, Gateway: "192.168.1.1", DNS: []string{"192.168.1.1"}}}
}

func TestAddressCheck(t *testing.T) {
	set := func(f func(*AddressSettings)) AddressSettings { s := manual("192.168.1.30"); f(&s); return s }
	for _, c := range []struct {
		name, code string
		s          AddressSettings
	}{
		{"good", "", manual("192.168.1.30")},
		{"dhcp", "", AddressSettings{IPv4: IPv4Settings{Method: "auto"}, IPv6: "disabled"}},
		{"no router, no names", "", set(func(s *AddressSettings) { s.IPv4.Gateway, s.IPv4.DNS = "", nil })},
		{"/31", "", AddressSettings{IPv4: IPv4Settings{Method: "manual", Address: "10.0.0.0", Prefix: 31}}},
		{"no method", "bad_request", AddressSettings{}},
		{"ipv6 method", "bad_request", set(func(s *AddressSettings) { s.IPv6 = "manual" })},
		{"dhcp with an address", "bad_request", AddressSettings{IPv4: IPv4Settings{Method: "auto", Address: "192.168.1.30"}}},
		{"not an address", "address_invalid", manual("192.168.1.300")},
		{"leading zero", "address_invalid", manual("192.168.01.30")},
		{"ipv6", "address_invalid", manual("fd00::1")},
		{"network", "address_invalid", manual("192.168.1.0")},
		{"broadcast", "address_invalid", manual("192.168.1.255")},
		{"loopback", "address_invalid", manual("127.0.0.1")},
		{"multicast", "address_invalid", manual("224.0.0.5")},
		{"reserved", "address_invalid", manual("250.0.0.5")},
		{"prefix 0", "prefix_invalid", set(func(s *AddressSettings) { s.IPv4.Prefix = 0 })},
		{"prefix 32", "prefix_invalid", set(func(s *AddressSettings) { s.IPv4.Prefix = 32 })},
		{"router elsewhere", "gateway_invalid", set(func(s *AddressSettings) { s.IPv4.Gateway = "192.168.2.1" })},
		{"router is the server", "gateway_invalid", set(func(s *AddressSettings) { s.IPv4.Gateway = "192.168.1.30" })},
		{"router is broadcast", "gateway_invalid", set(func(s *AddressSettings) { s.IPv4.Gateway = "192.168.1.255" })},
		{"no names", "dns_required", set(func(s *AddressSettings) { s.IPv4.DNS = nil })},
		{"bad names", "dns_invalid", set(func(s *AddressSettings) { s.IPv4.DNS = []string{"dns.example"} })},
		{"five names", "dns_invalid", set(func(s *AddressSettings) { s.IPv4.DNS = slices.Repeat([]string{"1.1.1.1"}, 5) })},
	} {
		err := c.s.Check()
		var ce *CodeError
		if c.code == "" && err != nil || c.code != "" && (!errors.As(err, &ce) || ce.Code != c.code) {
			t.Errorf("%s: %v, want %q", c.name, err, c.code)
		}
	}
}

func codeOf(err error) string {
	var ce *CodeError
	if errors.As(err, &ce) {
		return ce.Code
	}
	return ""
}

type trialEnv struct {
	*testing.T
	fake *fakebus.Fake
	nm   *NetworkManager
}

func newTrial(t *testing.T, ttl time.Duration) trialEnv {
	fake := fakebus.Start(t)
	return trialEnv{t, fake, &NetworkManager{Bus: &Bus{Conn: fake.Client(t), Timeout: 5 * time.Second}, AddressTTL: ttl}}
}

func (e trialEnv) start(s AddressSettings) {
	e.Helper()
	c, err := e.nm.ChangeAddress(context.Background(), fakebus.WiredUUID, s)
	if err != nil {
		e.Fatal(err)
	}
	if c.State != AddressApplying || c.Ready || c.Previous != "192.168.1.20" || c.Device != "enp1s0" || c.ExpiresIn < 1 {
		e.Fatalf("%+v", c)
	}
}

func (e trialEnv) until(what string, ok func(*AddressChange) bool) *AddressChange {
	e.Helper()
	end := time.Now().Add(15 * time.Second)
	for time.Now().Before(end) {
		if c := e.nm.AddressChange(context.Background()); c != nil && ok(c) {
			return c
		}
		time.Sleep(20 * time.Millisecond)
	}
	e.Fatalf("not %s: %+v; calls %v", what, e.nm.AddressChange(context.Background()), e.fake.Calls())
	return nil
}

func ready(c *AddressChange) bool { return c.Ready }

// now is the method in memory, on the disk and the address of the port.
func (e trialEnv) now() string {
	disk := "none"
	if p := e.fake.Profile(fakebus.WiredUUID, true); p != nil {
		disk = str(p["ipv4"], "method")
	}
	return str(e.fake.Profile(fakebus.WiredUUID, false)["ipv4"], "method") + " " + disk + " " +
		e.nm.address(context.Background(), "/org/freedesktop/NetworkManager/Devices/2", "")
}

func (e trialEnv) want(s string) {
	e.Helper()
	if got := e.now(); got != s {
		e.Errorf("memory, disk, port: %s, want %s", got, s)
	}
}

func TestAddressKept(t *testing.T) {
	e := newTrial(t, 20*time.Second)
	ctx := context.Background()
	if e.nm.AddressChange(ctx) != nil {
		t.Error("a change before the first one")
	}
	if _, err := e.nm.KeepAddress(ctx); codeOf(err) != "address_not_pending" {
		t.Error(err)
	}
	e.start(manual("192.168.1.30"))
	if _, err := e.nm.KeepAddress(ctx); codeOf(err) != "address_not_ready" {
		t.Error("kept before it was in force:", err)
	}
	if _, err := e.nm.ChangeAddress(ctx, fakebus.WiredUUID, manual("192.168.1.31")); codeOf(err) != "address_pending" {
		t.Error("a second change:", err)
	}
	c := e.until("ready", ready)
	if c.Address != "192.168.1.30" || c.State != AddressWaiting {
		t.Errorf("%+v", c)
	}
	e.want("manual auto 192.168.1.30") // a power cut now brings the old address back
	if c, err := e.nm.KeepAddress(ctx); err != nil || c.State != AddressKept || c.ExpiresIn != 0 {
		t.Fatal(c, err)
	}
	e.want("manual manual 192.168.1.30")
	if v := e.fake.Profile(fakebus.WiredUUID, true)["ipv4"]["route-metric"].Value(); v != int64(100) {
		t.Error("the rest of the profile is lost:", v)
	}
	if _, err := e.nm.RevertAddress(ctx); codeOf(err) != "address_not_pending" {
		t.Error(err)
	}
	list, err := e.nm.Connections(ctx)
	if err != nil || !list[0].Editable || list[1].Editable || list[0].IPv4.Address != "192.168.1.30" || list[0].IPv4.Prefix != 24 || list[0].IPv6Method != "auto" {
		t.Errorf("%+v %v", list, err)
	}
	// Back to DHCP: nothing of the manual settings is left.
	if _, err := e.nm.ChangeAddress(ctx, fakebus.WiredUUID, AddressSettings{IPv4: IPv4Settings{Method: "auto"}, IPv6: "disabled"}); err != nil {
		t.Fatal(err)
	}
	if c := e.until("ready", ready); c.Address != "192.168.1.20" || c.Previous != "192.168.1.30" {
		t.Errorf("%+v", c)
	}
	p := e.fake.Profile(fakebus.WiredUUID, false)
	if len(p["ipv4"]) != 2 || str(p["ipv6"], "method") != "disabled" {
		t.Errorf("%v", p)
	}
}

func TestAddressNotConfirmed(t *testing.T) {
	e := newTrial(t, 2*time.Second)
	e.start(manual("192.168.1.30"))
	e.until("ready", ready)
	e.until("returned", func(c *AddressChange) bool { return c.State == AddressReturned })
	e.want("auto auto 192.168.1.20")
	if _, err := e.nm.KeepAddress(context.Background()); codeOf(err) != "address_not_pending" {
		t.Error("kept after the end:", err)
	}
}

func TestAddressTakenBack(t *testing.T) {
	e := newTrial(t, 20*time.Second)
	e.start(manual("192.168.1.30"))
	e.until("ready", ready)
	if c, err := e.nm.RevertAddress(context.Background()); err != nil || c.State != AddressReturned {
		t.Fatal(c, err)
	}
	e.want("auto auto 192.168.1.20")
}

// NetworkManager restarts and forgets its checkpoint.
func TestAddressNetworkManagerRestarts(t *testing.T) {
	e := newTrial(t, 20*time.Second)
	e.start(manual("192.168.1.30"))
	e.until("ready", ready)
	e.fake.ForgetCheckpoints()
	e.until("returned", func(c *AddressChange) bool { return c.State == AddressReturned })
	e.want("auto auto 192.168.1.20")
}

// alpha-admin restarts: the new one knows nothing, NetworkManager goes back.
func TestAddressAdminRestarts(t *testing.T) {
	e := newTrial(t, 3*time.Second)
	e.start(manual("192.168.1.30"))
	e.until("ready", ready)
	ctx := context.Background()
	other := &NetworkManager{Bus: e.nm.Bus}
	if other.AddressChange(ctx) != nil {
		t.Error("the new process knows the change")
	}
	if _, err := other.ChangeAddress(ctx, fakebus.WiredUUID, manual("192.168.1.31")); codeOf(err) != "address_pending" {
		t.Error("a change over a running trial:", err)
	}
	e.until("returned", func(c *AddressChange) bool { return c.State == AddressReturned })
	e.want("auto auto 192.168.1.20")
}

func TestAddressRefused(t *testing.T) {
	ctx := context.Background()
	e := newTrial(t, 20*time.Second)
	if _, err := e.nm.ChangeAddress(ctx, fakebus.WifiUUID, manual("192.168.1.30")); codeOf(err) != "network_not_active" {
		t.Error("not active:", err)
	}
	if _, err := e.nm.ChangeAddress(ctx, "00000000-0000-0000-0000-000000000000", manual("192.168.1.30")); !errors.Is(err, ErrNotFound) {
		t.Error("unknown:", err)
	}
	// The settings do not apply: back at once.
	e.fake.Deny("Reapply")
	e.fake.Deny("ActivateConnection")
	e.start(manual("192.168.1.30"))
	e.until("failed", func(c *AddressChange) bool { return c.State == AddressFailed })
	e.want("auto auto 192.168.1.20")
	// polkit refuses: nothing is left behind.
	e.fake.Deny("CheckpointCreate")
	if _, err := e.nm.ChangeAddress(ctx, fakebus.WiredUUID, manual("192.168.1.30")); !errors.Is(err, ErrForbidden) {
		t.Error(err)
	}
	e.want("auto auto 192.168.1.20")
	if n := strings.Count(strings.Join(e.fake.Calls(), "\n"), "Update2 Проводное подключение 1 2"); n != 1 {
		t.Errorf("%d updates in memory", n)
	}
}
