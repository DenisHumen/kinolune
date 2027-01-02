// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path"
	"slices"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/desktop"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// The Desktop edition (DIST-062).

// homeFoldersEvery is how often the list of folders is looked at: a person
// chose one in the window and waits for its films.
const homeFoldersEvery = 3 * time.Second

// KeepHomeFolders makes a library of every folder a person chose in «Server
// setup», and takes the library away with the folder, until ctx ends. done is
// the file with the folders that have been through this: a library removed on
// the pages does not come back.
func (s *Server) KeepHomeFolders(ctx context.Context, settings, done string) {
	var seen time.Time
	settled := false
	for {
		at := time.Time{}
		if fi, err := os.Stat(settings); err == nil {
			at = fi.ModTime()
		}
		if !settled || !at.Equal(seen) {
			once, cancel := context.WithTimeout(ctx, 30*time.Second)
			err := s.homeFolders(once, settings, done)
			cancel()
			if settled, seen = err == nil, at; err != nil {
				s.log().Debug("folders of people", "err", err)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(homeFoldersEvery):
		}
	}
}

func (s *Server) homeFolders(ctx context.Context, settings, done string) error {
	want, err := desktop.Folders(settings)
	if err != nil {
		return err
	}
	var had []string
	b, err := os.ReadFile(done)
	if err == nil {
		err = json.Unmarshal(b, &had)
	}
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	fresh := slices.DeleteFunc(slices.Clone(want), func(f desktop.Folder) bool { return slices.Contains(had, f.Name) })
	gone := slices.DeleteFunc(slices.Clone(had), func(n string) bool {
		return slices.ContainsFunc(want, func(f desktop.Folder) bool { return f.Name == n })
	})
	if len(fresh) == 0 && len(gone) == 0 {
		return nil
	}
	if s.Media == nil || s.Accounts == nil {
		return errors.New("no media server")
	}
	people, err := s.Accounts.Do(ctx, privhelper.Request{Op: privhelper.OpUsers})
	if err != nil {
		return err
	}
	i := slices.IndexFunc(people.Users, func(u privhelper.User) bool { return u.Admin })
	if i < 0 {
		return errors.New("no administrator")
	}
	admin := people.Users[i].Name
	s.filmsMu.Lock()
	defer s.filmsMu.Unlock()
	all, err := s.mediaLibraries(ctx, admin)
	if err != nil {
		return err
	}
	save := func() error {
		b, err := json.Marshal(had)
		if err != nil {
			return err
		}
		return samba.WriteAtomic(done, b, 0o600)
	}
	find := func(name string) int {
		return slices.IndexFunc(all, func(l mediaLibrary) bool { return l.Path == path.Join(samba.MediaDir, name) })
	}
	for _, n := range gone {
		if i := find(n); i >= 0 {
			if err := s.Media.Do(ctx, admin, http.MethodDelete, fmt.Sprintf("libraries/%d", all[i].ID), nil, nil); err != nil {
				return err
			}
		}
		had = slices.DeleteFunc(had, func(x string) bool { return x == n })
		if err := save(); err != nil {
			return err
		}
	}
	for _, f := range fresh {
		if find(f.Name) < 0 {
			if f.Content == "" {
				f.Content = "video"
			}
			err := s.Media.Do(ctx, admin, http.MethodPost, "libraries",
				map[string]string{"name": f.Name, "path": path.Join(samba.MediaDir, f.Name), "content": f.Content}, nil)
			if err != nil {
				return err
			}
			s.log().Info("library of a person's folder", "name", f.Name)
		}
		had = append(had, f.Name)
		if err := save(); err != nil {
			return err
		}
	}
	return nil
}

type plainKey struct{}

// Local answers a browser on this very computer over plain HTTP, as
// http://localhost, and leaves everybody else to next. The certificate of the
// server is its own, and the first thing a person sees after turning the
// server on must not be a warning. Nothing leaves the computer: the client is
// on the loopback, and the name is checked, so that a page from outside cannot
// point its own name here.
func (s *Server) Local(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !loopbackOnly(r) || r.URL.Path == "/health" || r.URL.Path == "/healthz" {
			next.ServeHTTP(w, r)
			return
		}
		s.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), plainKey{}, true)))
	})
}

func loopbackOnly(r *http.Request) bool {
	from, err := netip.ParseAddrPort(r.RemoteAddr)
	if err != nil || !from.Addr().Unmap().IsLoopback() {
		return false
	}
	host := r.Host
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	return slices.Contains([]string{"localhost", "127.0.0.1", "::1", "[::1]"}, host)
}
