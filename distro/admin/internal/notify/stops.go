// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"encoding/json"
	"errors"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// Stops tells how the computer went down the last time (BUG-852): nobody may
// have been near a server without a screen. Started is called at every start
// of the system and Stopped when it shuts down in order.
type Stops struct {
	// Root is "/" on a real computer.
	Root string
	Dir  string
}

// stopsState is stops.json in Dir.
type stopsState struct {
	// Boot is the run that has not been shut down yet, "" after Stopped.
	Boot string `json:"boot,omitempty"`
	// Crashes that were told already: folders of systemd-pstore.
	Crashes []string `json:"crashes,omitempty"`
}

func (s Stops) at(p string) string { return filepath.Join(s.Root, p) }

func (s Stops) load() (st stopsState) {
	if b, err := os.ReadFile(filepath.Join(s.Dir, "stops.json")); err == nil {
		_ = json.Unmarshal(b, &st)
	}
	return st
}

func (s Stops) save(st stopsState) error {
	b, err := json.Marshal(st)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(s.Dir, 0o770); err != nil {
		return err
	}
	p := filepath.Join(s.Dir, "stops.json")
	f, err := os.OpenFile(p+".new", os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o640)
	if err != nil {
		return err
	}
	_, err = f.Write(b)
	// What it is for is a power cut.
	if err := errors.Join(err, f.Sync(), f.Close()); err != nil {
		return err
	}
	return os.Rename(p+".new", p)
}

// Started remembers this run. ok: the one before did not end in order, and n says so.
func (s Stops) Started() (n Notice, ok bool, err error) {
	b, err := os.ReadFile(s.at("proc/sys/kernel/random/boot_id"))
	if err != nil {
		return n, false, err
	}
	boot, st := strings.TrimSpace(string(b)), s.load()
	if st.Boot == boot {
		return n, false, nil // The service was restarted, not the computer.
	}
	cut := st.Boot != ""
	// After a failed update /var is the one from before it, taken from a
	// running system: that one was shut down in order.
	if _, err := os.Stat(s.at("run/kinolune-var-restored")); err == nil {
		cut = false
	}
	found := s.crashes()
	reason := ""
	for _, dir := range slices.Sorted(maps.Keys(found)) {
		if !slices.Contains(st.Crashes, dir) {
			reason = found[dir]
		}
	}
	switch {
	case reason != "":
		n, ok = Notice{Key: "stop:crash", Code: CodeCrashed, Level: Warning, Params: map[string]string{"reason": reason}}, true
	case cut && s.watchdog():
		n, ok = Notice{Key: "stop:crash", Code: CodeCrashed, Level: Warning, Params: map[string]string{"reason": hung}}, true
	case cut:
		n, ok = Notice{Key: "stop:cut", Code: CodeStoppedHard, Level: Info}, true
	}
	return n, ok, s.save(stopsState{Boot: boot, Crashes: slices.Sorted(maps.Keys(found))})
}

// Stopped: the system shuts down in order.
func (s Stops) Stopped() error {
	st := s.load()
	st.Boot = ""
	return s.save(st)
}

// crashes are the last words of the kernel that systemd-pstore.service has
// saved, by folder; errors it lived on with are not among them.
func (s Stops) crashes() map[string]string {
	out := map[string]string{}
	root := s.at("var/lib/systemd/pstore")
	_ = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.Type().IsRegular() {
			return nil
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return nil
		}
		if r := crashReason(string(b)); r != "" {
			if dir, err := filepath.Rel(root, filepath.Dir(p)); err == nil {
				out[dir] = r
			}
		}
		return nil
	})
	return out
}

// watchdog: the last restart was its work (WDIOF_CARDRESET), where the device tells.
func (s Stops) watchdog() bool {
	all, _ := filepath.Glob(s.at("sys/class/watchdog/*/bootstatus"))
	return slices.ContainsFunc(all, func(p string) bool {
		b, _ := os.ReadFile(p)
		n, _ := strconv.ParseUint(strings.TrimSpace(string(b)), 0, 32)
		return n&0x20 != 0
	})
}

var (
	kmsgPrefix = regexp.MustCompile(`^(?:<\d+>)?(?:\[\s*\d+\.\d+\](?:\[[^\]]*\])?\s*)?`)
	crashCause = regexp.MustCompile(`^(?:BUG: |kernel BUG at |Oops: |general protection fault|watchdog: BUG|VFS: )`)
)

// hung is said in English, as what the kernel writes.
const hung = "the system did not answer for two minutes (watchdog)"

const panicLine = "Kernel panic - not syncing: "

// crashReason is the panic and what led to it in one line, "" without a panic.
func crashReason(log string) string {
	var cause, place, end string
	for _, l := range strings.Split(log, "\n") {
		l = strings.TrimSpace(kmsgPrefix.ReplaceAllString(l, ""))
		switch {
		case end == "" && strings.HasPrefix(l, panicLine):
			end = strings.TrimPrefix(l, panicLine)
		case cause == "" && crashCause.MatchString(l):
			cause = l
		case place == "" && strings.HasPrefix(l, "RIP: "):
			place = l
		}
	}
	if end == "" {
		return ""
	}
	parts := slices.DeleteFunc([]string{cause, place, end}, func(p string) bool { return p == "" })
	r := []rune(strings.Join(parts, "; "))
	return string(r[:min(len(r), 300)])
}
