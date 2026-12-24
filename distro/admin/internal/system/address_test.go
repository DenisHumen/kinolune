// SPDX-License-Identifier: MPL-2.0

package system

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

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
	return trialEnv{t, fake, &NetworkManager{Bus: &Bus{Conn: fake.Client(t), Timeout: 5 * time.Second}, AddressTTL: ttl, Reach: answers}}
}

func answers(context.Context, string, string, string) (bool, error) { return true, nil }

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
		e.nm.address(context.Background(), "/org/freedesktop/NetworkManager/Devices/2", "", nil)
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

func fixed(list ...string) dbus.Variant {
	var out []map[string]dbus.Variant
	for _, a := range list {
		out = append(out, map[string]dbus.Variant{"address": dbus.MakeVariant(a), "prefix": dbus.MakeVariant(uint32(24))})
	}
	return dbus.MakeVariant(out)
}

// What the form does not show, or what a person did not touch, stays.
func TestAddressLeavesTheRest(t *testing.T) {
	dhcp := map[string]dbus.Variant{"method": dbus.MakeVariant("auto"), "dns-data": dbus.MakeVariant([]string{"9.9.9.9"}), "ignore-auto-dns": dbus.MakeVariant(true),
		"address-data": fixed("10.0.0.7"), "route-metric": dbus.MakeVariant(int64(50))}
	two := map[string]dbus.Variant{"method": dbus.MakeVariant("manual"), "dns-data": dbus.MakeVariant([]string{"192.168.1.1"}),
		"gateway": dbus.MakeVariant("192.168.1.1"), "address-data": fixed("192.168.1.20", "192.168.1.21")}
	auto := AddressSettings{IPv4: IPv4Settings{Method: "auto"}, IPv6: "disabled"}
	for _, c := range []struct {
		name  string
		v4    map[string]dbus.Variant
		s     AddressSettings
		want  SavedIPv4
		noDNS bool // ignore-auto-dns after it
	}{
		{"dhcp stays, only IPv6 changes", dhcp, auto,
			SavedIPv4{IPv4Settings{Method: "auto", DNS: []string{"9.9.9.9"}}, []string{"10.0.0.7/24"}}, true},
		{"dhcp to a fixed one", dhcp, manual("192.168.1.30"),
			SavedIPv4{manual("192.168.1.30").IPv4, []string{"10.0.0.7/24"}}, false},
		{"the first of two", two, manual("192.168.1.30"),
			SavedIPv4{manual("192.168.1.30").IPv4, []string{"192.168.1.21/24"}}, false},
		{"only the name servers", two, manual("192.168.1.20"),
			SavedIPv4{manual("192.168.1.20").IPv4, []string{"192.168.1.21/24"}}, false},
		{"the second becomes the first", two, manual("192.168.1.21"),
			SavedIPv4{manual("192.168.1.21").IPv4, nil}, false},
		{"two to dhcp", two, auto,
			SavedIPv4{IPv4Settings{Method: "auto"}, []string{"192.168.1.21/24"}}, false},
	} {
		old := profile{"ipv4": c.v4, "ipv6": {"method": dbus.MakeVariant("auto"), "dns-data": dbus.MakeVariant([]string{"fd00::1"})}}
		before := fmt.Sprint(old)
		got := c.s.apply(old)
		if x := ipv4Of(got); fmt.Sprintf("%+v", *x) != fmt.Sprintf("%+v", c.want) {
			t.Errorf("%s: %+v, want %+v", c.name, *x, c.want)
		}
		if boolean(got["ipv4"], "ignore-auto-dns") != c.noDNS {
			t.Errorf("%s: ignore-auto-dns %v", c.name, got["ipv4"]["ignore-auto-dns"])
		}
		if c.s.IPv6 == "" && fmt.Sprint(got["ipv6"]) != fmt.Sprint(old["ipv6"]) || c.s.IPv6 == "disabled" && len(got["ipv6"]) != 1 {
			t.Errorf("%s: ipv6 %v", c.name, got["ipv6"])
		}
		if fmt.Sprint(old) != before {
			t.Errorf("%s: the old profile is changed", c.name)
		}
	}
	s := AddressSettings{IPv4: IPv4Settings{Method: "auto"}, IPv6: "auto"}
	old := profile{"ipv4": dhcp, "ipv6": {"method": dbus.MakeVariant("manual"), "dns-data": dbus.MakeVariant([]string{"fd00::1"}), "gateway": dbus.MakeVariant("fd00::1"), "address-data": fixed("fd00::2")}}
	if v6 := s.apply(old)["ipv6"]; str(v6, "method") != "auto" || len(v6) != 2 || len(strs(v6, "dns-data")) != 1 {
		t.Errorf("ipv6 %v", v6)
	}
}

// The same through NetworkManager: a fixed address beside DHCP is not taken
// for the one the router gave.
func TestAddressExtra(t *testing.T) {
	ctx := context.Background()
	e := newTrial(t, 20*time.Second)
	e.fake.EditProfile(fakebus.WiredUUID, func(s map[string]map[string]dbus.Variant) {
		s["ipv4"] = map[string]dbus.Variant{"method": dbus.MakeVariant("manual"), "gateway": dbus.MakeVariant("192.168.1.1"),
			"dns-data": dbus.MakeVariant([]string{"9.9.9.9"}), "address-data": fixed("192.168.1.20", "192.168.1.21")}
	})
	e.start(manual("192.168.1.30"))
	e.until("ready", ready)
	if _, err := e.nm.KeepAddress(ctx); err != nil {
		t.Fatal(err)
	}
	list, err := e.nm.Connections(ctx)
	if err != nil || !slices.Equal(list[0].IPv4.Extra, []string{"192.168.1.21/24"}) || list[0].IPv4.Address != "192.168.1.30" {
		t.Fatalf("%+v %v", list[0].IPv4, err)
	}
	if _, err := e.nm.ChangeAddress(ctx, fakebus.WiredUUID, AddressSettings{IPv4: IPv4Settings{Method: "auto"}}); err != nil {
		t.Fatal(err)
	}
	if c := e.until("ready", ready); c.Address != "192.168.1.20" || c.Previous != "192.168.1.30" {
		t.Errorf("%+v", c)
	}
}

func TestAddressOfPort(t *testing.T) {
	ctx := context.Background()
	for _, key := range []string{"controller", "master"} {
		e := newTrial(t, 20*time.Second)
		// The controller by the UUID of its network: a person sees its name.
		e.fake.EditProfile(fakebus.WiredUUID, func(s map[string]map[string]dbus.Variant) {
			s["connection"][key] = dbus.MakeVariant(fakebus.WifiUUID)
		})
		list, err := e.nm.Connections(ctx)
		if err != nil || list[0].Editable || list[0].Controller != "HomeWiFi" || list[1].Controller != "" {
			t.Errorf("%s: %+v %v", key, list, err)
		}
		if _, err := e.nm.ChangeAddress(ctx, fakebus.WiredUUID, manual("192.168.1.30")); codeOf(err) != "address_of_port" || !errors.Is(err, ErrConflict) {
			t.Errorf("%s: %v", key, err)
		}
	}
}

func TestAddressChecks(t *testing.T) {
	e := newTrial(t, 20*time.Second)
	var mu sync.Mutex
	silent := map[string]bool{"router": true, "names": true}
	e.nm.Reach = func(_ context.Context, what, device, address string) (bool, error) {
		mu.Lock()
		defer mu.Unlock()
		if device != "enp1s0" || (what == "router") != (address == "192.168.1.1") {
			t.Errorf("asked for %s %s %s", what, device, address)
		}
		return !silent[what], nil
	}
	state := func(want ...string) func(*AddressChange) bool {
		return func(c *AddressChange) bool {
			var got []string
			for _, x := range c.Checks {
				got = append(got, x.What+" "+x.State)
			}
			return c.Ready && slices.Equal(got, want)
		}
	}
	e.start(manual("192.168.1.30"))
	e.until("asked", state("router checking", "names checking"))
	e.until("silent", state("router silent", "names silent"))
	mu.Lock()
	silent["router"] = false
	mu.Unlock()
	e.until("answered later", state("router ok", "names silent"))
	// It does not decide.
	if c, err := e.nm.KeepAddress(context.Background()); err != nil || c.State != AddressKept {
		t.Error(c, err)
	}
	// Without a router there is nothing to ask.
	s := manual("192.168.1.31")
	s.IPv4.Gateway, s.IPv4.DNS = "", nil
	if _, err := e.nm.ChangeAddress(context.Background(), fakebus.WiredUUID, s); err != nil {
		t.Fatal(err)
	}
	e.until("no router", state("router none"))
	if _, err := e.nm.RevertAddress(context.Background()); err != nil {
		t.Fatal(err)
	}
	// What cannot be checked is not told.
	var asked atomic.Int32
	e.nm.Reach = func(context.Context, string, string, string) (bool, error) {
		asked.Add(1)
		return false, errUnknown
	}
	if _, err := e.nm.ChangeAddress(context.Background(), fakebus.WiredUUID, manual("192.168.1.32")); err != nil {
		t.Fatal(err)
	}
	e.until("left out", func(c *AddressChange) bool { return c.Ready && asked.Load() == 2 && len(c.Checks) == 0 })
}

func TestNeighbours(t *testing.T) {
	const table = `IP address       HW type     Flags       HW address            Mask     Device
192.168.1.1      0x1         0x2         52:54:00:12:35:02     *        enp1s0
192.168.1.99     0x1         0x0         00:00:00:00:00:00     *        enp1s0
`
	for a, want := range map[string]bool{"192.168.1.1": true, "192.168.1.99": false, "192.168.1.9": false} {
		if inNeighbours(table, a) != want {
			t.Error(a)
		}
	}
}
