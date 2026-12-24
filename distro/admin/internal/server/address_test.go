// SPDX-License-Identifier: MPL-2.0

package server

import (
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system/fakebus"
)

func manualAddress(addr string) map[string]any {
	return map[string]any{"ipv6": "auto", "ipv4": map[string]any{"method": "manual", "address": addr, "prefix": 24,
		"gateway": "192.168.1.1", "dns": []string{"192.168.1.1"}}}
}

func (c *client) addressChange(t *testing.T) map[string]any {
	t.Helper()
	r := c.do("GET", "/api/v1/network", nil)
	want(t, r, 200, "")
	x, _ := r.body["address_change"].(map[string]any)
	return x
}

func (c *client) waitAddress(t *testing.T, ok func(map[string]any) bool) map[string]any {
	t.Helper()
	for end := time.Now().Add(15 * time.Second); time.Now().Before(end); time.Sleep(30 * time.Millisecond) {
		if x := c.addressChange(t); x != nil && ok(x) {
			return x
		}
	}
	t.Fatalf("the address change stays at %v", c.addressChange(t))
	return nil
}

func TestAddressAPI(t *testing.T) {
	e := newEnv(t)
	e.srv.Network.(*system.NetworkManager).AddressTTL = 20 * time.Second
	c := e.admin()
	const path = "/api/v1/network/connections/" + fakebus.WiredUUID + "/address"
	const keep, change = "/api/v1/network/address-change/confirm", "/api/v1/network/address-change"
	if c.addressChange(t) != nil {
		t.Error("a change nobody asked for")
	}
	want(t, c.do("PUT", "/api/v1/network/connections/x/address", manualAddress("192.168.1.30")), 400, "bad_request")
	want(t, c.do("PUT", path, map[string]any{"ipv4": map[string]any{"method": "auto"}, "routes": 1}), 400, "bad_request")
	want(t, c.do("PUT", path, manualAddress("192.168.1.255")), 400, "address_invalid")
	want(t, c.do("PUT", "/api/v1/network/connections/"+fakebus.WifiUUID+"/address", manualAddress("192.168.1.30")), 409, "network_not_active")
	want(t, c.do("POST", keep, nil), 409, "address_not_pending")
	want(t, c.do("DELETE", change, nil), 409, "address_not_pending")

	// Nothing happens before the second step, and the token is for these values.
	r := c.do("PUT", path, manualAddress("192.168.1.30"))
	want(t, r, 409, "confirmation_required")
	other := manualAddress("192.168.1.31")
	other["confirm"] = r.body["confirm_token"]
	want(t, c.do("PUT", path, other), 409, "confirmation_invalid")
	if n := len(e.bus.Calls()); n != 0 {
		t.Fatalf("reached NetworkManager: %q", e.bus.Calls())
	}
	start := func(addr string) {
		t.Helper()
		body := manualAddress(addr)
		r := c.do("PUT", path, body)
		want(t, r, 409, "confirmation_required")
		body["confirm"] = r.body["confirm_token"]
		r = c.do("PUT", path, body)
		want(t, r, 202, "")
		if x := r.body["address_change"].(map[string]any); x["state"] != "applying" || x["address"] != addr || x["previous"] == "" || x["expires_in"] != float64(20) {
			t.Errorf("%v", x)
		}
	}
	ready := func(x map[string]any) bool { return x["ready"] == true }
	start("192.168.1.30")
	want(t, c.do("PUT", path, manualAddress("192.168.1.31")), 409, "address_pending")
	c.waitAddress(t, ready)
	r = c.do("DELETE", change, nil)
	want(t, r, 200, "")
	if x := r.body["address_change"].(map[string]any); x["state"] != "returned" {
		t.Errorf("%v", x)
	}
	start("192.168.1.30")
	c.waitAddress(t, ready)
	want(t, c.do("POST", keep, nil), 200, "")
	if x := c.addressChange(t); x["state"] != "kept" || x["address"] != "192.168.1.30" {
		t.Errorf("%v", x)
	}
	r = c.do("GET", "/api/v1/network/connections", nil)
	want(t, r, 200, "")
	if !strings.Contains(r.raw, `"address":"192.168.1.30","prefix":24,"gateway":"192.168.1.1","dns":["192.168.1.1"]`) {
		t.Error(r.raw)
	}
	if !slices.ContainsFunc(e.bus.Calls(), func(s string) bool { return strings.HasPrefix(s, "Save ") }) {
		t.Error("not saved")
	}
}
