// SPDX-License-Identifier: MPL-2.0

// Package tasks is the server's history of what was done and what runs now
// (DIST-066): who began it, how far it is, how it ended.
//
// Two kinds of programs write it, each its own tasks: the web daemon (every
// change through the API) and the root jobs (copies, moves, checks). The
// history is one small file in Dir. What runs also has a file in Live, on
// tmpfs, which its program keeps locked: the kernel lets go of the lock when
// the program ends, however it ends, so a task never "runs" for ever.
package tasks

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// Where Kinolune OS keeps them; both belong to root and the group alpha-admin.
const (
	DefaultDir  = "/var/lib/alpha/tasks"
	DefaultLive = "/run/kinolune-tasks"
)

// States.
const (
	Running = "running"
	OK      = "ok"
	Failed  = "failed"
	Stopped = "stopped" // by a person
	Cut     = "cut"     // the program or the server went down in the middle
)

// Task of the history.
type Task struct {
	ID string `json:"id"`
	// Kind is a stable code (pool_create, backup …), worded by the pages.
	Kind string `json:"kind"`
	// Object it is about: the name of a pool, a person, a copy.
	Object string `json:"object,omitempty"`
	// Disk it is about, by disks.Names.Ref.
	Disk string `json:"disk,omitempty"`
	// User who began it; empty: the server itself.
	User  string     `json:"user,omitempty"`
	Start time.Time  `json:"start"`
	End   *time.Time `json:"end,omitempty"`
	State string     `json:"state"`
	// Error: why it failed, in the words of the program.
	Error string `json:"error,omitempty"`
	// Code of the error, if the program has one: the pages word it.
	Code string `json:"code,omitempty"`
	// CanStop: a stop is safe, what was done stays whole.
	CanStop bool `json:"can_stop,omitempty"`
	// Progress of what runs, 0–1; nil: not known.
	Progress *float64 `json:"progress,omitempty"`
	// Reboot ends it well: the installation of an update.
	Reboot bool   `json:"reboot,omitempty"`
	Boot   string `json:"boot,omitempty"`
}

// Limits of the history.
const (
	MaxCount = 1000
	MaxAge   = 180 * 24 * time.Hour
)

// lockWait for other programs that write the history.
const lockWait = 10 * time.Second

// ErrStopped is the cause of the context of a task that a person stopped.
var ErrStopped = errors.New("stopped by a person")

// ErrNotRunning: nothing to stop.
var ErrNotRunning = errors.New("no such task runs, or it cannot be stopped")

// Store is the history.
type Store struct {
	Dir, Live string
	Now       func() time.Time
	// Boot of the machine (/proc/sys/kernel/random/boot_id).
	Boot func() string
	// Every: how often Run looks at the progress and for a stop (2 s).
	Every time.Duration
}

// Default is the history of the system.
func Default() *Store { return &Store{Dir: DefaultDir, Live: DefaultLive} }

func (s *Store) now() time.Time {
	if s.Now != nil {
		return s.Now().UTC().Truncate(time.Second)
	}
	return time.Now().UTC().Truncate(time.Second)
}

func (s *Store) boot() string {
	if s.Boot != nil {
		return s.Boot()
	}
	b, _ := os.ReadFile("/proc/sys/kernel/random/boot_id")
	return strings.TrimSpace(string(b))
}

// readFile without following a link: root reads here what the web daemon may
// have put there.
func readFile(path string) ([]byte, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return io.ReadAll(io.LimitReader(f, 4<<20))
}

func (s *Store) path() string { return filepath.Join(s.Dir, "tasks.json") }

func (s *Store) read() ([]Task, error) {
	b, err := readFile(s.path())
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var l []Task
	if json.Unmarshal(b, &l) != nil {
		return nil, nil // damaged: the history begins anew, the work goes on
	}
	return l, nil
}

// change the history under its lock; f returns nil to leave it as it is.
func (s *Store) change(f func([]Task) []Task) error {
	lf, err := os.OpenFile(filepath.Join(s.Dir, "lock"), os.O_RDWR|os.O_CREATE|syscall.O_NOFOLLOW, 0o660)
	if err != nil {
		return err
	}
	defer lf.Close()
	_ = lf.Chmod(0o660) // whatever the umask; only its owner can
	// The history must not hold up the work it tells about.
	for end := time.Now().Add(lockWait); ; time.Sleep(10 * time.Millisecond) {
		if err = syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err == nil {
			break
		}
		if time.Now().After(end) {
			return err
		}
	}
	l, err := s.read()
	if err != nil {
		return err
	}
	out := f(l)
	if out == nil {
		return nil
	}
	old := s.now().Add(-MaxAge)
	out = slices.DeleteFunc(out, func(t Task) bool { return t.State != Running && t.Start.Before(old) })
	for i := 0; len(out) > MaxCount && i < len(out); {
		if out[i].State == Running {
			i++
			continue
		}
		out = slices.Delete(out, i, i+1)
	}
	b, err := json.Marshal(out)
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(s.Dir, ".tasks-*")
	if err != nil {
		return err
	}
	_, err = tmp.Write(append(b, '\n'))
	err = errors.Join(err, tmp.Chmod(0o660), tmp.Close())
	if err == nil {
		err = os.Rename(tmp.Name(), s.path())
	}
	if err != nil {
		_ = os.Remove(tmp.Name())
	}
	return err
}

func validID(id string) bool {
	b, err := hex.DecodeString(id)
	return err == nil && len(b) == 8
}

func (s *Store) live(id string) string { return filepath.Join(s.Live, id) }
func (s *Store) stop(id string) string { return filepath.Join(s.Live, id+".stop") }

// Active is a task of this program that runs.
type Active struct {
	s    *Store
	task Task
	file *os.File
}

// Begin notes that t has begun.
func (s *Store) Begin(t Task) (*Active, error) {
	var id [8]byte
	_, _ = rand.Read(id[:])
	t.ID, t.State, t.End, t.Error, t.Code, t.Boot = hex.EncodeToString(id[:]), Running, nil, "", "", s.boot()
	if t.Start.IsZero() {
		t.Start = s.now()
	}
	// Locked before anybody can read of it.
	f, err := os.OpenFile(s.live(t.ID), os.O_RDWR|os.O_CREATE|os.O_EXCL, 0o640)
	if err != nil {
		return nil, err
	}
	_ = f.Chmod(0o640)
	err = syscall.Flock(int(f.Fd()), syscall.LOCK_EX)
	if err == nil {
		err = s.change(func(l []Task) []Task { return append(l, t) })
	}
	if err != nil {
		_ = os.Remove(f.Name())
		f.Close()
		return nil, err
	}
	return &Active{s: s, task: t, file: f}, nil
}

// Progress 0–1; less: not known.
func (a *Active) Progress(p float64) {
	text := ""
	if p >= 0 {
		text = strconv.FormatFloat(min(p, 1), 'f', 4, 64)
	}
	_ = a.file.Truncate(0)
	_, _ = a.file.WriteAt([]byte(text), 0)
}

// stopAsked by a person.
func (a *Active) stopAsked() bool {
	_, err := os.Stat(a.s.stop(a.task.ID))
	return err == nil
}

// End of the task: state and, if it failed, why.
func (a *Active) End(state, why string) error { return a.end(state, "", why) }

// Fail ends the task with the code of its error and the words of the program.
func (a *Active) Fail(code, why string) error { return a.end(Failed, code, why) }

func (a *Active) end(state, code, why string) error {
	now := a.s.now()
	err := a.s.change(func(l []Task) []Task {
		i := slices.IndexFunc(l, func(t Task) bool { return t.ID == a.task.ID })
		if i < 0 {
			return nil
		}
		l[i].State, l[i].End, l[i].Error, l[i].Code = state, &now, short(why), code
		return l
	})
	_ = os.Remove(a.s.stop(a.task.ID))
	_ = os.Remove(a.s.live(a.task.ID))
	a.file.Close()
	return err
}

// Drop the task from the history: another one tells about the same.
func (a *Active) Drop() {
	_ = a.s.change(func(l []Task) []Task {
		return slices.DeleteFunc(l, func(t Task) bool { return t.ID == a.task.ID })
	})
	_ = os.Remove(a.s.live(a.task.ID))
	a.file.Close()
}

func short(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if r := []rune(s); len(r) > 500 {
		s = string(r[:500]) + "…"
	}
	return s
}

// List of the history, newest first, with the progress of what runs.
func (s *Store) List() ([]Task, error) {
	l, err := s.read()
	if err != nil {
		return nil, err
	}
	dead := map[string]bool{}
	for i := range l {
		if t := &l[i]; t.State == Running {
			if p, ok := s.alive(t.ID); ok {
				t.Progress = p
			} else {
				dead[t.ID] = true
			}
		}
	}
	if len(dead) > 0 {
		if l, err = s.bury(dead); err != nil {
			return nil, err
		}
	}
	slices.Reverse(l)
	slices.SortStableFunc(l, func(a, b Task) int { return b.Start.Compare(a.Start) })
	return l, nil
}

// bury what its program has left without a word.
func (s *Store) bury(dead map[string]bool) (l []Task, err error) {
	boot, now := s.boot(), s.now()
	err = s.change(func(was []Task) []Task {
		l = was
		for i := range l {
			t := &l[i]
			// Read again under the lock: it may have ended well just now.
			if t.State != Running {
				continue
			}
			p, ok := s.alive(t.ID)
			if ok || !dead[t.ID] {
				t.Progress = p
				continue
			}
			if t.State = Cut; t.Reboot && t.Boot != boot {
				t.State = OK
			}
			t.End = &now
			_ = os.Remove(s.live(t.ID))
			_ = os.Remove(s.stop(t.ID))
		}
		out := slices.Clone(l)
		for i := range out {
			out[i].Progress = nil // of the moment, not of the history
		}
		return out
	})
	return l, err
}

func (s *Store) alive(id string) (progress *float64, ok bool) {
	f, err := os.Open(s.live(id))
	if err != nil {
		return nil, false
	}
	defer f.Close()
	if syscall.Flock(int(f.Fd()), syscall.LOCK_SH|syscall.LOCK_NB) == nil {
		return nil, false // nobody holds it
	}
	b := make([]byte, 16)
	n, _ := f.Read(b)
	if p, err := strconv.ParseFloat(string(b[:n]), 64); err == nil && p >= 0 && p <= 1 {
		return &p, true
	}
	return nil, true
}

// Stop asks a task that can be stopped to end; it does so within seconds.
func (s *Store) Stop(id string) (Task, error) {
	l, err := s.List()
	if err != nil {
		return Task{}, err
	}
	i := slices.IndexFunc(l, func(t Task) bool { return t.ID == id })
	if i < 0 || !validID(id) || l[i].State != Running || !l[i].CanStop {
		return Task{}, ErrNotRunning
	}
	f, err := os.OpenFile(s.stop(id), os.O_WRONLY|os.O_CREATE|syscall.O_NOFOLLOW, 0o640)
	if err != nil {
		return l[i], err
	}
	return l[i], f.Close()
}

// --- who asked -------------------------------------------------------------------------

// askTTL: a job that begins later than this after the wish has begun by itself.
const askTTL = 5 * time.Minute

func (s *Store) askFile(key string) string {
	return filepath.Join(s.Live, "ask-"+base64.RawURLEncoding.EncodeToString([]byte(key)))
}

// Ask notes that user has asked for the job key; the job itself begins in
// another program a moment later and takes the name from here.
func (s *Store) Ask(key, user string) error {
	if len(key) > 150 {
		return errors.New("the key is too long")
	}
	tmp, err := os.CreateTemp(s.Live, ".ask-*")
	if err != nil {
		return err
	}
	_, err = tmp.WriteString(user)
	err = errors.Join(err, tmp.Chmod(0o640), tmp.Close())
	if err == nil {
		err = os.Rename(tmp.Name(), s.askFile(key))
	}
	if err != nil {
		_ = os.Remove(tmp.Name())
	}
	return err
}

// Unask: the job does not begin after all.
func (s *Store) Unask(key string) { _ = os.Remove(s.askFile(key)) }

// asked by whom; the wish is used up.
func (s *Store) asked(key string) string {
	p := s.askFile(key)
	fi, err := os.Lstat(p)
	if err != nil || !fi.Mode().IsRegular() {
		return ""
	}
	b, _ := readFile(p)
	_ = os.Remove(p)
	if time.Since(fi.ModTime()) > askTTL || len(b) > 64 {
		return ""
	}
	return string(b)
}

// Run f as a task. key is the one of Ask; progress may be nil. Without a
// history (the folder is not there) the work is done all the same.
func (s *Store) Run(ctx context.Context, key string, t Task, progress func(context.Context) float64, f func(context.Context) error) error {
	if key != "" {
		t.User = s.asked(key)
	}
	a, err := s.Begin(t)
	if err != nil {
		return f(ctx)
	}
	job, cancel := context.WithCancelCause(ctx)
	done := make(chan struct{})
	watched := make(chan struct{})
	go func() {
		defer close(watched)
		every := s.Every
		if every <= 0 {
			every = 2 * time.Second
		}
		tick := time.NewTicker(every)
		defer tick.Stop()
		for {
			if progress != nil {
				a.Progress(progress(job))
			}
			select {
			case <-done:
				return
			case <-tick.C:
			}
			if t.CanStop && a.stopAsked() {
				cancel(ErrStopped)
			}
		}
	}()
	err = f(job)
	stopped := errors.Is(err, ErrStopped) || err != nil && errors.Is(context.Cause(job), ErrStopped)
	close(done)
	cancel(nil)
	<-watched
	switch {
	case stopped:
		_ = a.End(Stopped, "")
	case err != nil && ctx.Err() != nil:
		_ = a.End(Cut, "")
	case err != nil:
		_ = a.End(Failed, err.Error())
	default:
		_ = a.End(OK, "")
	}
	return err
}
