// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/hex"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system/fakebus"
)

type probing struct{ ok bool }

func (p probing) Do(_ context.Context, q privhelper.Request) (privhelper.Response, error) {
	if q.Op != privhelper.OpNetProbe {
		return privhelper.Response{}, privhelper.ErrBadRequest
	}
	return privhelper.Response{OK: true, NetProbe: &privhelper.NetProbe{OK: p.ok, MS: 14}}, nil
}

func TestWifiRoutes(t *testing.T) {
	e := newEnv(t)
	c := e.admin()
	r := c.do("POST", "/api/v1/network/wifi/scan", nil)
	want(t, r, http.StatusOK, "")
	if !strings.Contains(r.raw, `"ssid":"New6"`) {
		t.Fatal(r.raw)
	}
	id := hex.EncodeToString([]byte("New6"))
	want(t, c.do("POST", "/api/v1/network/wifi/connect", map[string]string{"id": id}), http.StatusBadRequest, "password_required")
	r = c.do("POST", "/api/v1/network/wifi/connect", map[string]string{"id": id, "password": fakebus.WifiPassword})
	want(t, r, http.StatusAccepted, "")
	for range 200 {
		if r = c.do("GET", "/api/v1/network/wifi", nil); strings.Contains(r.raw, `"state":"kept"`) {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if !strings.Contains(r.raw, `"state":"kept"`) || strings.Contains(r.raw, fakebus.WifiPassword) {
		t.Fatal(r.raw)
	}
	want(t, c.do("POST", "/api/v1/network/wifi/trial/confirm", nil), http.StatusConflict, "wifi_not_pending")
	want(t, c.do("DELETE", "/api/v1/network/wifi/trial", nil), http.StatusConflict, "wifi_not_pending")
	want(t, c.do("DELETE", "/api/v1/network/wifi/saved/x", nil), http.StatusBadRequest, "bad_request")
	want(t, c.do("DELETE", "/api/v1/network/wifi/saved/"+fakebus.WiredUUID, nil), http.StatusNotFound, "not_found")
	want(t, c.do("DELETE", "/api/v1/network/wifi/saved/"+fakebus.NewWifiUUID, nil), http.StatusNoContent, "")
}

func TestNetworkCheckRoute(t *testing.T) {
	e := newEnv(t)
	e.srv.Backups = probing{}
	c := e.admin()
	r := c.do("POST", "/api/v1/network/check", nil)
	want(t, r, http.StatusOK, "")
	if !strings.Contains(r.raw, `"what":"cable","state":"ok"`) {
		t.Error(r.raw)
	}
}
