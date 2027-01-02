// SPDX-License-Identifier: MPL-2.0

package server

import (
	"encoding/json"
	"net/http"
	"os"
	"sync"
	"time"
)

// demoAccount is the media server in the owner's account (SUB-044): eight
// seconds after the sign-in began the person is done. The state it comes to
// is ALPHA_ADMIN_DEMO_ACCOUNT (ready, plus_required, separate, ask,
// waiting_for_device, off, removed, unreachable, unsupported, or none: a
// build without the service); an answer makes it ready.
type demoAccount struct {
	sync.Mutex
	end      string
	provider string
	asked    time.Time
	in       bool
	open     bool
}

func (a *demoAccount) status() map[string]any {
	if a.end == "none" {
		return map[string]any{"available": false, "state": "signed_out", "providers": []string{}, "lets_in": false}
	}
	out := map[string]any{"available": true, "state": "signed_out", "providers": []string{"apple", "google"}}
	waited := time.Since(a.asked)
	switch {
	case a.in || a.provider != "" && waited > 8*time.Second:
		a.in = true
		out["provider"], out["state"] = a.provider, a.end
		if waited < 11*time.Second {
			out["state"] = "joining"
		}
	case a.provider != "":
		out["state"] = "signing_in"
		out["page"] = map[string]any{"url": "https://example.org/signin/demo", "user_code": "BCDF-GHJK", "expires_in_secs": int((10*time.Minute - waited).Seconds())}
	}
	a.open = a.open || out["state"] == "ready"
	out["lets_in"] = a.open
	return out
}

func (a *demoAccount) serve(on func(string, func(http.ResponseWriter, *http.Request))) {
	a.end = os.Getenv("ALPHA_ADMIN_DEMO_ACCOUNT")
	if a.end == "" {
		a.end = "ready"
	}
	answer := func(change func(*http.Request)) func(http.ResponseWriter, *http.Request) {
		return func(w http.ResponseWriter, r *http.Request) {
			a.Lock()
			defer a.Unlock()
			change(r)
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(a.status())
		}
	}
	forget := func(*http.Request) { a.provider, a.in = "", false }
	on("GET /api/v1/system/account", answer(func(*http.Request) {}))
	on("PUT /api/v1/system/account", answer(func(r *http.Request) {
		var v map[string]bool
		_ = json.NewDecoder(r.Body).Decode(&v)
		if len(v) > 0 {
			a.end = "ready"
		}
	}))
	on("DELETE /api/v1/system/account", answer(func(r *http.Request) {
		forget(r)
		a.open = a.open && r.URL.Query().Get("close") != "true"
	}))
	on("POST /api/v1/system/account/sign-in", answer(func(r *http.Request) {
		var v struct{ Provider string }
		_ = json.NewDecoder(r.Body).Decode(&v)
		a.provider, a.in, a.asked = v.Provider, false, time.Now()
	}))
	on("DELETE /api/v1/system/account/sign-in", answer(func(r *http.Request) {
		if a.status()["state"] == "signing_in" {
			forget(r)
		}
	}))
}
