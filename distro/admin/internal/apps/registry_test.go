// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestRegistry(t *testing.T) {
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/token" {
			fmt.Fprintf(w, `{"token":"for %s"}`, r.URL.Query().Get("scope"))
			return
		}
		if r.Header.Get("Authorization") != "Bearer for repository:a/b:pull" {
			w.Header().Set("WWW-Authenticate", `Bearer realm="`+srv.URL+`/token",service="x"`)
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		if r.URL.Path != "/v2/a/b/manifests/1" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.Header().Set("Docker-Content-Digest", digest("e"))
	}))
	defer srv.Close()
	r := Registry{Scheme: "http"}
	host := strings.TrimPrefix(srv.URL, "http://")
	if d, err := r.Digest(context.Background(), host+"/a/b:1"); err != nil || d != digest("e") {
		t.Error(d, err)
	}
	if _, err := r.Digest(context.Background(), host+"/a/b:2"); !errors.Is(err, ErrNoImage) {
		t.Error(err)
	}
	if d, err := r.Digest(context.Background(), "x@"+digest("f")); err != nil || d != digest("f") {
		t.Error(d, err)
	}
}
