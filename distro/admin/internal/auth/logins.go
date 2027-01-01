// SPDX-License-Identifier: MPL-2.0

package auth

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"
)

// Login is one line of the list of log-ins (DIST-067).
type Login struct {
	Time time.Time `json:"time"`
	// User is empty when nobody here has the name that was typed: it may be
	// a password in the wrong field.
	User  string `json:"user"`
	Addr  string `json:"addr"`
	Agent string `json:"agent,omitempty"`
	// Failed tries one after another, the last at Time; 0: logged in.
	Failed int `json:"failed,omitempty"`
}

// Logins remembers the last ones over a restart. A session ends after half an
// hour without use, so who was here at night is only seen in this list.
type Logins struct {
	File string // "" keeps them in memory
	Keep int    // default 300

	mu   sync.Mutex
	list []Login // newest last
	read bool
}

// together: failed tries of one name from one address within this time are
// one line, so that guessing does not push the rest out of the list.
const together = time.Hour

func (l *Logins) load() {
	if l.read {
		return
	}
	l.read = true
	if l.File != "" {
		if b, err := os.ReadFile(l.File); err == nil {
			_ = json.Unmarshal(b, &l.list)
		}
	}
}

// Add writes one down.
func (l *Logins) Add(n Login) error {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.load()
	n.Time = n.Time.UTC().Truncate(time.Second)
	if n.Failed > 0 {
		for i := len(l.list) - 1; i >= 0 && n.Time.Sub(l.list[i].Time) < together; i-- {
			if o := l.list[i]; o.Failed > 0 && o.User == n.User && o.Addr == n.Addr {
				n.Failed += o.Failed
				l.list = slices.Delete(l.list, i, i+1)
				break
			}
		}
	}
	l.list = append(l.list, n)
	keep := l.Keep
	if keep <= 0 {
		keep = 300
	}
	if over := len(l.list) - keep; over > 0 {
		l.list = slices.Delete(l.list, 0, over)
	}
	return l.save()
}

func (l *Logins) save() error {
	if l.File == "" {
		return nil
	}
	b, err := json.Marshal(l.list)
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(l.File), ".logins-")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.Write(b)
	if e := tmp.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return os.Rename(tmp.Name(), l.File)
}

// List is newest first; of one person, or of everybody for "".
func (l *Logins) List(user string) []Login {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.load()
	out := []Login{}
	for _, n := range slices.Backward(l.list) {
		if user == "" || n.User == user {
			out = append(out, n)
		}
	}
	return out
}

// CleanAgent is what a browser says about itself, short and printable.
func CleanAgent(s string) string {
	s = strings.Map(func(r rune) rune {
		if r > unicode.MaxASCII || !unicode.IsPrint(r) {
			return -1
		}
		return r
	}, s)
	return s[:min(len(s), 300)]
}
