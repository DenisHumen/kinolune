// SPDX-License-Identifier: MPL-2.0

// Package nodes is the datacenter of Kinolune OS (DIST-078): servers that
// know each other and can be managed from any of them. None is the main one.
//
// Servers talk over the port of the web control, but by their own protocol
// of TLS (ALPN), where both sides show their certificate. A certificate is
// known by its fingerprint: there is no common authority to steal. A server
// gets in when people compare one code on both (join.go). No password leaves
// a server.
package nodes

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"sync"
	"time"
)

// File holds the list of servers inside the state directory.
const File = "datacenter.json"

// MaxServers bounds the list: a home, not a cloud.
const MaxServers = 32

// Member is a server of the datacenter.
type Member struct {
	// ID is made anew at every join, so a removal is final: nobody who has
	// not heard of it can bring the same entry back.
	ID          string `json:"id"`
	Name        string `json:"name"`
	Fingerprint string `json:"fingerprint"`
	// Addrs are host:port, the last one that worked first.
	Addrs   []string `json:"addrs,omitempty"`
	Version string   `json:"version,omitempty"`
	// Stamp orders changes of this entry (Unix ms, always growing).
	Stamp   int64 `json:"stamp"`
	Removed bool  `json:"removed,omitempty"`
}

type state struct {
	// Self is the ID of this server ("" before the first join).
	Self    string   `json:"self,omitempty"`
	Members []Member `json:"members,omitempty"`
}

// Store is the list on disk.
type Store struct {
	path string
	now  func() time.Time

	mu sync.Mutex
	st state
}

// Errors.
var (
	ErrUnknown = errors.New("no such server")
	ErrFull    = fmt.Errorf("a datacenter has at most %d servers", MaxServers)
)

// Open reads the list in dir. A file that cannot be read is an error:
// starting with an empty list would silently drop the other servers.
func Open(dir string, now func() time.Time) (*Store, error) {
	if now == nil {
		now = time.Now
	}
	s := &Store{path: filepath.Join(dir, File), now: now}
	b, err := os.ReadFile(s.path)
	if errors.Is(err, os.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(b, &s.st); err != nil {
		return nil, fmt.Errorf("%s: %w", s.path, err)
	}
	return s, nil
}

// save writes st and, when that worked, makes it the current one.
func (s *Store) save(st state) error {
	b, err := json.MarshalIndent(st, "", " ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(s.path), ".tmp-"+File)
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.Write(b)
	if err == nil {
		err = tmp.Sync()
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Rename(tmp.Name(), s.path)
	}
	if err == nil {
		s.st = st
	}
	return err
}

func (s *Store) copyLocked() state {
	st := state{Self: s.st.Self, Members: slices.Clone(s.st.Members)}
	for i := range st.Members {
		st.Members[i].Addrs = slices.Clone(st.Members[i].Addrs)
	}
	return st
}

// Self is the ID of this server, "" while it is alone.
func (s *Store) Self() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.st.Self
}

// All is every entry, removed ones too: what servers tell each other.
func (s *Store) All() []Member {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.copyLocked().Members
}

// Others are the servers beside this one, by name.
func (s *Store) Others() []Member {
	self := s.Self()
	var out []Member
	for _, m := range s.All() {
		if !m.Removed && m.ID != self {
			out = append(out, m)
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Name != out[j].Name {
			return out[i].Name < out[j].Name
		}
		return out[i].ID < out[j].ID
	})
	return out
}

// Get is another server by ID.
func (s *Store) Get(id string) (Member, bool) {
	for _, m := range s.Others() {
		if m.ID == id {
			return m, true
		}
	}
	return Member{}, false
}

// ByFingerprint is another server by its certificate.
func (s *Store) ByFingerprint(fp string) (Member, bool) {
	for _, m := range s.Others() {
		if fp != "" && m.Fingerprint == fp {
			return m, true
		}
	}
	return Member{}, false
}

func (s *Store) stamp(old int64) int64 { return max(s.now().UnixMilli(), old+1) }

// Update tells the others the new name, addresses and version of this server.
// Nothing is written when nothing changed.
func (s *Store) Update(me Member) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	st := s.copyLocked()
	for i, m := range st.Members {
		if m.ID != st.Self || m.Removed {
			continue
		}
		if m.Name == me.Name && m.Version == me.Version && slices.Equal(m.Addrs, me.Addrs) {
			return nil
		}
		st.Members[i].Name, st.Members[i].Version, st.Members[i].Addrs = me.Name, me.Version, me.Addrs
		st.Members[i].Stamp = s.stamp(m.Stamp)
		return s.save(st)
	}
	return nil
}

// Reached puts the address that worked first. It is this server's own
// knowledge, so the entry keeps its stamp.
func (s *Store) Reached(id, addr string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	st := s.copyLocked()
	for i, m := range st.Members {
		if m.ID != id || m.Removed || (len(m.Addrs) > 0 && m.Addrs[0] == addr) {
			continue
		}
		rest := slices.DeleteFunc(m.Addrs, func(a string) bool { return a == addr })
		st.Members[i].Addrs = clip(append([]string{addr}, rest...))
		return s.save(st)
	}
	return nil
}

func clip(addrs []string) []string { return addrs[:min(len(addrs), 8)] }

// Remove takes a server out for everybody.
func (s *Store) Remove(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	st := s.copyLocked()
	for i, m := range st.Members {
		if m.ID == id && !m.Removed {
			st.Members[i].Removed = true
			st.Members[i].Addrs = nil
			st.Members[i].Stamp = s.stamp(m.Stamp)
			return s.save(st)
		}
	}
	return ErrUnknown
}

// Leave forgets everybody: this server is alone again.
func (s *Store) Leave() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.save(state{})
}

// Merge takes in what another server of the datacenter knows. A removal
// always wins, otherwise the newer entry does. Removed here: this server was
// taken out and is alone again.
func (s *Store) Merge(theirs []Member) (changed, removedHere bool, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	st := s.copyLocked()
	if st.Self == "" {
		return false, false, nil
	}
	for _, t := range theirs {
		if !t.valid() {
			continue
		}
		i := slices.IndexFunc(st.Members, func(m Member) bool { return m.ID == t.ID })
		switch {
		case i < 0:
			// Two live entries of one certificate: the server joined again.
			st.Members = append(st.Members, t)
			changed = true
		case st.Members[i].Removed, !t.Removed && t.Stamp <= st.Members[i].Stamp:
		case t.ID == st.Self && !t.Removed: // only this server writes about itself
		case t.Fingerprint != st.Members[i].Fingerprint: // never another key under a known ID
		default:
			st.Members[i] = t
			changed = true
		}
		if t.ID == st.Self && t.Removed {
			return true, true, s.save(state{})
		}
	}
	if !changed {
		return false, false, nil
	}
	if live(st.Members) > MaxServers {
		return false, false, ErrFull
	}
	return true, false, s.save(st)
}

func live(ms []Member) (n int) {
	for _, m := range ms {
		if !m.Removed {
			n++
		}
	}
	return n
}

func (m Member) valid() bool {
	return m.ID != "" && len(m.ID) <= 64 && len(m.Name) <= 255 && len(m.Fingerprint) == 95 && len(m.Addrs) <= 8
}

// found makes this server the first one of a new datacenter.
func (s *Store) found(me Member) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.st.Self != "" {
		return nil
	}
	me.ID, me.Stamp = newID(), s.stamp(0)
	return s.save(state{Self: me.ID, Members: []Member{me}})
}

// add writes a new server down.
func (s *Store) add(m Member) (Member, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if live(s.st.Members) >= MaxServers {
		return Member{}, ErrFull
	}
	st := s.copyLocked()
	// It joins again after it lost its list: the old entry goes.
	for i, o := range st.Members {
		if o.Fingerprint == m.Fingerprint && !o.Removed {
			st.Members[i].Removed, st.Members[i].Addrs, st.Members[i].Stamp = true, nil, s.stamp(o.Stamp)
		}
	}
	m.ID, m.Stamp = newID(), s.stamp(0)
	st.Members = append(st.Members, m)
	return m, s.save(st)
}

// enter takes the list of the datacenter this server was let into.
func (s *Store) enter(self string, members []Member) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !slices.ContainsFunc(members, func(m Member) bool { return m.ID == self && !m.Removed }) {
		return ErrUnknown
	}
	return s.save(state{Self: self, Members: slices.Clone(members)})
}
