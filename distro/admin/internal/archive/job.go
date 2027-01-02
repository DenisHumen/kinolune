// SPDX-License-Identifier: MPL-2.0

package archive

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Jobs: they take hours and run in a unit of their own, one per archive.
const (
	// JobNightly: new files get their protection, now and then a part of the
	// old ones is read and compared.
	JobNightly = "nightly"
	JobSync    = "sync"
	// JobSyncAnyway: the person has said that so many files were deleted on
	// purpose.
	JobSyncAnyway = "sync-anyway"
	JobRestore    = "restore"
)

// checkEvery and checkPart: a twentieth of the archive is read every week.
const (
	checkEvery = 7 * 24 * time.Hour
	checkPart  = "5"
)

// State is what the last runs said.
type State struct {
	LastSync  time.Time `json:"last_sync,omitzero"`
	LastCheck time.Time `json:"last_check,omitzero"`
	// Held: so many files are gone or changed that the protection waits: the
	// old ones can still be brought back.
	Held int `json:"held,omitempty"`
	// Errors that the last check found in files; Broken of them could not be put right.
	Errors int `json:"errors,omitempty"`
	Broken int `json:"broken,omitempty"`
	// Error: why the last run stopped.
	Error string `json:"error,omitempty"`
	// Restore: the slot whose files are being brought back.
	Restore string `json:"restore,omitempty"`
	// Lost: files that could not be brought back.
	Lost int `json:"lost,omitempty"`
	// Used bytes of each disk with files at the last sync.
	Used map[string]uint64 `json:"used,omitempty"`
}

func loadState(p Paths, name string) State {
	var st State
	if b, err := os.ReadFile(p.stateFile(name)); err == nil {
		_ = json.Unmarshal(b, &st)
	}
	return st
}

func saveState(p Paths, name string, st State) error {
	b, err := json.Marshal(st)
	if err != nil {
		return err
	}
	return writeFile(p.stateFile(name), string(b)+"\n")
}

// States of a disk.
const (
	DiskOK      = "ok"
	DiskMissing = "missing"
	// DiskFilling: its files are being brought back.
	DiskFilling = "rebuilding"
)

// States of an archive, the worst first.
const (
	StateDown       = "down"
	StateRestoring  = "rebuilding"
	StateDegraded   = "degraded"
	StateHeld       = "held"
	StateFailed     = "failed"
	StateProtecting = "protecting"
	StateChecking   = "checking"
	StateOK         = "ok"
)

// DiskStatus is a disk with its state.
type DiskStatus struct {
	Disk
	State string `json:"state"`
	// Device: its node, when it is there.
	Device string `json:"device,omitempty"`
	Free   uint64 `json:"free"`
}

// Status is how an archive is doing.
type Status struct {
	Archive
	State string `json:"state"`
	Size  uint64 `json:"size"`
	Free  uint64 `json:"free"`
	// Job that runs now, "" for none; Progress of it, 0–1, -1: not known yet.
	Job      string       `json:"job,omitempty"`
	Progress float64      `json:"progress"`
	Disks    []DiskStatus `json:"disks"`
	Last     State        `json:"last"`
}

func jobUnit(name string) string { return "kinolune-archive-" + name + ".service" }

// Status looks at the disks and at the job.
func (m *Manager) Status(ctx context.Context, a Archive) Status {
	s := Status{Archive: a, State: StateOK, Progress: -1, Last: loadState(m.Paths, a.Name)}
	missing := false
	for _, d := range a.Disks {
		x := DiskStatus{Disk: d, State: DiskOK}
		dir := m.Paths.dir(a, d.Slot)
		dev, err := filepath.EvalSymlinks(filepath.Join(m.Paths.ByUUID, d.UUID))
		if err == nil {
			x.Device = dev
		}
		size, free := usage(dir)
		if err != nil || !m.mounted(dir) || size == 0 {
			x.State, missing = DiskMissing, true
		} else {
			x.Free = free
			if d.Slot != ParitySlot {
				s.Size, s.Free = s.Size+size, s.Free+free
			}
			if d.Slot == s.Last.Restore {
				x.State = DiskFilling
			}
		}
		s.Disks = append(s.Disks, x)
	}
	if out, _ := m.Run.Run(ctx, "", "systemctl", "show", "-P", "ActiveState,Environment", jobUnit(a.Name)); strings.Contains(out, "activ") && !strings.Contains(out, "inactive") {
		s.Job = JobSync
		if _, job, ok := strings.Cut(out, "ARCHIVE_JOB="); ok {
			s.Job = strings.Fields(job + " ")[0]
		}
		var phase string
		phase, s.Progress = progress(m.Paths.logFile(a.Name))
		if phase == "scrub" {
			s.State = StateChecking
		} else {
			s.State = StateProtecting
		}
	}
	switch {
	case !m.mounted(m.Paths.mount(a)):
		s.State = StateDown
	case missing:
		s.State = StateDegraded
	case s.Last.Restore != "":
		if s.State = StateRestoring; s.Job == "" {
			s.State = StateFailed
		}
	case s.Job != "":
	case s.Last.Held > 0:
		s.State = StateHeld
	case s.Last.Error != "" || s.Last.Broken > 0:
		s.State = StateFailed
	}
	return s
}

// usage of the filesystem at dir (tests replace it).
var usage = func(dir string) (size, free uint64) {
	var st syscall.Statfs_t
	if syscall.Statfs(dir, &st) != nil {
		return 0, 0
	}
	return st.Blocks * uint64(st.Bsize), st.Bavail * uint64(st.Bsize)
}

// used is what the files at dir take; free room that btrfs keeps back is not used.
func used(dir string) uint64 {
	var st syscall.Statfs_t
	if syscall.Statfs(dir, &st) != nil {
		return 0
	}
	return (st.Blocks - st.Bfree) * uint64(st.Bsize)
}

// Start runs a job in its unit.
func (m *Manager) Start(ctx context.Context, a Archive, job string) error {
	unit := jobUnit(a.Name)
	_, _ = m.Run.Run(ctx, "", "systemctl", "reset-failed", unit)
	if _, err := m.run(ctx, "systemd-run", "--unit="+unit, "--collect", "--service-type=exec", "--setenv=ARCHIVE_JOB="+job,
		"--property=Nice=10", "--property=IOSchedulingClass=idle",
		"--description=Kinolune OS: the archive "+a.Name+" ("+job+")",
		"/usr/libexec/alpha/alpha-admin-priv", "archive-"+job, a.Name); err != nil {
		return refuse(RefuseBusy)
	}
	return nil
}

// Do is the job itself, in its unit.
func (m *Manager) Do(ctx context.Context, name, job string) error {
	a, ok := Get(m.Paths, name)
	if !ok {
		return fmt.Errorf("no archive %q", name)
	}
	st := loadState(m.Paths, name)
	err := m.do(ctx, a, job, &st)
	st.Error = ""
	if err != nil {
		st.Error = err.Error()
	}
	return errors.Join(err, saveState(m.Paths, name, st))
}

func (m *Manager) do(ctx context.Context, a Archive, job string, st *State) error {
	for _, d := range a.Disks {
		if !m.mounted(m.Paths.dir(a, d.Slot)) {
			return refuse(RefuseMissing)
		}
	}
	// A disk that went away and came back is written again. An archive that is
	// not mounted is protected all the same.
	for _, d := range a.data() {
		_ = showDisk(m.Paths.mount(a), m.Paths.files(a, d.Slot))
	}
	// A restore that was cut off comes first, whatever was asked: a sync over
	// a disk that is half full would forget the rest.
	if st.Restore != "" {
		if err := m.restore(ctx, a, st); err != nil {
			return err
		}
		job = JobSync
	}
	if err := m.sync(ctx, a, job == JobSyncAnyway, st); err != nil || st.Held > 0 {
		return err
	}
	if job != JobNightly || now().Sub(st.LastCheck) < checkEvery {
		return nil
	}
	return m.check(ctx, a, st)
}

// snapraid runs a command; its log tells how far it is.
func (m *Manager) snapraid(ctx context.Context, a Archive, args ...string) (sums map[string]int, err error) {
	logFile := m.Paths.logFile(a.Name)
	_ = os.Remove(logFile)
	// --gui writes how far it is into the log.
	all := append([]string{"--gui", "-c", m.Paths.raidConf(a.Name), "-l", logFile}, args...)
	out, err := m.Run.Run(ctx, "", "snapraid", all...)
	sums = summary(logFile)
	if err != nil {
		lines := strings.Split(strings.TrimSpace(out), "\n")
		err = fmt.Errorf("snapraid %s: %w: %s", args[len(args)-1], err, strings.Join(lines[max(0, len(lines)-4):], " "))
	}
	return sums, err
}

// tooMany: a sync after it would forget what a mistake, a program or an empty
// disk has taken away.
func tooMany(equal, gone int) bool {
	return gone >= 50 && gone > equal/4 || gone > 0 && equal == 0
}

func (m *Manager) sync(ctx context.Context, a Archive, anyway bool, st *State) error {
	sums, err := m.snapraid(ctx, a, "diff")
	// "diff" ends with 2 when there is something to do.
	if _, ok := sums["equal"]; !ok {
		return err
	}
	st.Held = 0
	if gone := sums["removed"] + sums["updated"]; !anyway && tooMany(sums["equal"]+sums["moved"]+sums["restored"], gone) {
		st.Held = gone
		return nil
	}
	args := []string{}
	if anyway {
		args = append(args, "--force-empty")
	}
	if _, err := m.snapraid(ctx, a, append(args, "sync")...); err != nil {
		return err
	}
	st.LastSync, st.Used = now().UTC(), map[string]uint64{}
	for _, d := range a.data() {
		st.Used[d.Slot] = used(m.Paths.dir(a, d.Slot))
	}
	return nil
}

// check reads a part of the archive and puts right what does not fit.
func (m *Manager) check(ctx context.Context, a Archive, st *State) error {
	sums, err := m.snapraid(ctx, a, "-p", checkPart, "-o", "0", "scrub")
	bad := sums["error_io"] + sums["error_data"]
	if bad == 0 {
		if err == nil {
			st.LastCheck, st.Errors, st.Broken = now().UTC(), 0, 0
		}
		return err
	}
	st.Errors, st.Broken = bad, bad
	fixed, err := m.snapraid(ctx, a, "-e", "fix")
	if st.Broken = fixed["error_unrecoverable"]; err != nil && st.Broken == 0 {
		st.Broken = bad
		return err
	}
	st.LastCheck = now().UTC()
	return nil
}

func (m *Manager) restore(ctx context.Context, a Archive, st *State) error {
	slot := st.Restore
	sums, err := m.snapraid(ctx, a, "-d", slot, "fix")
	st.Lost = sums["error_unrecoverable"]
	if err != nil && st.Lost == 0 {
		return err
	}
	if slot != ParitySlot {
		// SnapRAID keeps no owners and no labels.
		if err := m.own(ctx, m.Paths.files(a, slot)); err != nil {
			return err
		}
	}
	st.Restore = ""
	return saveState(m.Paths, a.Name, *st)
}

// own gives everything in dir to the people of the media folder.
func (m *Manager) own(ctx context.Context, dir string) error {
	media, err := os.Stat(m.Paths.Media)
	if err != nil {
		return err
	}
	uid, gid := 0, 0
	if sys, ok := media.Sys().(*syscall.Stat_t); ok {
		uid, gid = int(sys.Uid), int(sys.Gid)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := fs.WalkDir(root.FS(), ".", func(at string, d fs.DirEntry, err error) error {
		if err != nil || d.Type()&fs.ModeSymlink != 0 {
			return err
		}
		mode := fs.FileMode(0o664)
		if d.IsDir() {
			mode = media.Mode().Perm() | fs.ModeSetgid
		}
		if m.Chown != nil {
			if err := root.Lchown(at, uid, gid); err != nil {
				return err
			}
		}
		return root.Chmod(at, mode)
	}); err != nil {
		return err
	}
	_, err = m.run(ctx, "chcon", "-R", "-h", storage.MediaContext, dir)
	return err
}

// summary reads "summary:NAME:NUMBER" of a log.
func summary(file string) map[string]int {
	out := map[string]int{}
	b, _ := os.ReadFile(file)
	for _, m := range summaryRE.FindAllStringSubmatch(string(b), -1) {
		out[m[1]], _ = strconv.Atoi(m[2])
	}
	return out
}

var (
	summaryRE = regexp.MustCompile(`(?m)^summary:([a-z_]+):(\d+)$`)
	runRE     = regexp.MustCompile(`(?m)^run:pos:\d+:\d+:\d+:(\d+)`)
	commandRE = regexp.MustCompile(`(?m)^command:(\w+)$`)
)

// progress reads the end of the log: which command runs and how far it is.
func progress(file string) (command string, done float64) {
	f, err := os.Open(file)
	if err != nil {
		return "", -1
	}
	defer f.Close()
	head := make([]byte, 4096)
	n, _ := f.ReadAt(head, 0)
	if m := commandRE.FindSubmatch(head[:n]); m != nil {
		command = string(m[1])
	}
	fi, err := f.Stat()
	if err != nil {
		return command, -1
	}
	tail := make([]byte, 16<<10)
	n, _ = f.ReadAt(tail, max(0, fi.Size()-int64(len(tail))))
	if all := runRE.FindAllSubmatch(tail[:n], -1); len(all) > 0 {
		p, _ := strconv.Atoi(string(all[len(all)-1][1]))
		return command, float64(p) / 100
	}
	return command, -1
}

// Progress of the job of the archive name, 0–1; -1: not known.
func (m *Manager) Progress(name string) float64 {
	_, p := progress(m.Paths.logFile(name))
	return p
}

// Nightly starts the nightly job of every archive.
func (m *Manager) Nightly(ctx context.Context) error {
	var err error
	for _, a := range List(m.Paths) {
		if m.Status(ctx, a).Job == "" {
			err = errors.Join(err, m.Start(ctx, a, JobNightly))
		}
	}
	return err
}
