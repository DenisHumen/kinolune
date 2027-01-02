// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// Retention of copies: by age, and by the number of days, weeks and months
// that have a copy. restic counts ages back from the newest copy, so with ages
// alone the first copy after a year's pause, or under a clock a year ahead,
// would delete all the others. Never --keep-last: copies with a date in the
// future would push the real ones out.
var retention = []string{"--keep-within-daily", "14d", "--keep-within-weekly", "2m", "--keep-within-monthly", "1y",
	"--keep-daily", "14", "--keep-weekly", "9", "--keep-monthly", "12"}

const (
	pruneEvery = 7 * 24 * time.Hour
	dataEvery  = 7 * 24 * time.Hour
	trialEvery = 30 * 24 * time.Hour
	trialFiles = 20
)

func (m *Manager) progress(id, phase string, percent float64) {
	b, _ := json.Marshal(progress{phase, percent})
	_ = os.WriteFile(filepath.Join(m.RunDir, "progress-"+id), b, 0o600)
}

// Progress of the job or the restore id, 0–1; -1: not known.
func (m *Manager) Progress(id string) float64 {
	var p progress
	if !ValidID(id) || readJSON(filepath.Join(m.RunDir, "progress-"+id), &p) != nil {
		return -1
	}
	return p.Percent
}

func (m *Manager) raise(key, code, level string, params map[string]string) {
	if m.Notices.Raise != nil {
		m.Notices.Raise(notify.Notice{Key: key, Code: code, Level: level, Params: params})
	}
}

func (m *Manager) resolve(key string) {
	if m.Notices.Resolve != nil {
		m.Notices.Resolve(key)
	}
}

// Job is one run of a target (alpha-backup@<id>.service): copy, thin out,
// check. How it ended is in the status and, if badly, in a notice.
func (m *Manager) Job(ctx context.Context, id string) error {
	return m.queued(ctx, id, func() error {
		t, err := m.Target(id)
		if err != nil {
			return err
		}
		if !t.Confirmed {
			return invalid("the recovery key is not confirmed")
		}
		_ = os.Remove(m.stopFile(id))
		st := m.status(id).known(m.now())
		st.Running, st.Started, st.Error, st.Details = true, m.now().UTC().Truncate(time.Second), "", ""
		m.progress(id, "backup", 0)
		if err := m.saveStatus(id, st); err != nil {
			return err
		}
		jobErr := m.open(ctx, t, func(ctx context.Context, env []string) error {
			if len(t.Retired) > 0 {
				if err := m.removeRetired(ctx, env, t); err != nil {
					m.log().Warn("the old recovery key still works", "id", id, "err", err)
				}
			}
			return m.copyAndCheck(ctx, t, env, &st)
		})
		if jobErr != nil && ctx.Err() != nil {
			code := FailStopped
			if os.Remove(m.stopFile(id)) == nil || errors.Is(context.Cause(ctx), tasks.ErrStopped) {
				code = FailCanceled
			}
			jobErr = failed(code, "the job was stopped: %w", jobErr)
		}
		st.Running = false
		_ = os.Remove(filepath.Join(m.RunDir, "progress-"+id))
		m.finish(t, &st, jobErr)
		return errors.Join(jobErr, m.saveStatus(id, st))
	})
}

func (m *Manager) finish(t Target, st *Status, err error) {
	if err != nil {
		code := ErrorCode(err)
		text := snapshotsShort(err)
		if code == FailCanceled {
			st.Error = code // the owner knows
			m.log().Info("backup stopped by the owner", "id", t.ID)
			return
		}
		if code == FailDamaged || code == FailMismatch {
			st.CheckError = text
			m.raise("check:"+t.ID, notify.CodeBackupCheckFailed, notify.Critical, map[string]string{"name": t.Name, "id": t.ID, "reason": code, "error": text})
		} else {
			m.raise("backup:"+t.ID, notify.CodeBackupFailed, notify.Critical, map[string]string{"name": t.Name, "id": t.ID, "reason": code, "error": text})
		}
		st.Error, st.Details = code, text
		m.log().Error("backup failed", "id", t.ID, "code", code, "err", err)
		return
	}
	for _, k := range []string{"backup:", "stale:"} {
		m.resolve(k + t.ID)
	}
	if st.CheckError == "" {
		m.resolve("check:" + t.ID)
	}
	if t.Kind == KindUSB {
		m.raise("disk:"+t.ID, notify.CodeBackupDiskDone, notify.Info, map[string]string{"name": t.Name, "id": t.ID})
	}
	m.log().Info("backup done", "id", t.ID, "added", st.Added, "copies", len(st.Copies))
}

func snapshotsShort(err error) string {
	s := strings.Join(strings.Fields(err.Error()), " ")
	if r := []rune(s); len(r) > 300 {
		s = string(r[:300]) + "…"
	}
	return s
}

// copyAndCheck: the disk is mounted, env is restic's.
func (m *Manager) copyAndCheck(ctx context.Context, t Target, env []string, st *Status) error {
	done, err := m.mountSources(ctx, t)
	defer done()
	if err != nil {
		return err
	}
	// A lock of a job that was cut off (only locks of dead processes go).
	if err := m.Restic(ctx, env, nil, "unlock"); err != nil {
		return err
	}
	args := []string{"backup", "--json", "--host", m.NASName(), "--tag", "kinolune", "--exclude", sourceRoot + "/*/media/.snapshots", path.Join(sourceRoot, systemSource)}
	for _, s := range t.Sources {
		args = append(args, path.Join(sourceRoot, s))
	}
	id := ""
	err = m.Restic(ctx, env, &lines{f: func(b []byte) {
		var j struct {
			Type    string  `json:"message_type"`
			Percent float64 `json:"percent_done"`
			Added   int64   `json:"data_added_packed"`
			ID      string  `json:"snapshot_id"`
		}
		if json.Unmarshal(b, &j) != nil {
			return
		}
		switch j.Type {
		case "status":
			m.progress(t.ID, "backup", j.Percent)
		case "summary":
			id, st.Added = j.ID, j.Added
		}
	}}, args...)
	if err != nil {
		if ErrorCode(err) == FailFull {
			// What was half sent takes space: free it, the old copies stay.
			_ = m.Restic(ctx, env, nil, "unlock")
			_ = m.Restic(ctx, env, nil, "prune")
		}
		return err
	}
	now := m.now().UTC().Truncate(time.Second)

	m.progress(t.ID, "prune", 0)
	forget := append([]string{"forget", "--group-by", "host", "--tag", "kinolune"}, retention...)
	prune := now.Sub(st.Pruned) >= pruneEvery
	if prune {
		forget = append(forget, "--prune")
	}
	if err := m.Restic(ctx, env, nil, forget...); err != nil {
		return err
	}
	if prune {
		st.Pruned = now
	}
	if st.Copies, err = m.copies(ctx, env); err != nil {
		return err
	}

	m.progress(t.ID, "check", 0)
	check := []string{"check"}
	parts, part := 8, st.DataPart%8+1
	if t.Kind == KindS3 {
		// Reading back costs traffic: the whole copy once a year.
		parts, part = 52, st.DataPart%52+1
	} else if t.Kind == KindSFTP {
		// It may be in another house: the whole copy in half a year.
		parts, part = 26, st.DataPart%26+1
	}
	data := now.Sub(st.DataChecked) >= dataEvery
	if data {
		// Without reading the data a changed byte goes unnoticed.
		check = append(check, fmt.Sprintf("--read-data-subset=%d/%d", part, parts))
	}
	if err := m.Restic(ctx, env, nil, check...); err != nil {
		return err
	}
	st.Checked = now
	if data {
		st.DataChecked, st.DataPart = now, part
		st.Unread = max(st.Unread-1, 0)
	}
	if len(st.Suspect) > 0 || now.Sub(st.Trial) >= trialEvery {
		m.progress(t.ID, "trial", 0)
		bad, missing, err := m.trial(ctx, env, id, st.Suspect)
		if len(bad) > 0 {
			st.Suspect, st.Unread = append(bad, missing...), parts
		}
		if err != nil {
			return err
		}
		if len(st.Suspect) > 0 && len(missing) == 0 {
			st.Unread = 0 // the very files that failed are right again
		}
		st.Trial, st.Suspect = now, nil
	}
	if st.Unread == 0 {
		st.CheckError = ""
	}
	st.Success = now
	return nil
}

// trial restores files and compares them with the source: those that failed
// the last time, then some at random. bad ones came back different or not at
// all; missing suspects are not in this copy.
func (m *Manager) trial(ctx context.Context, env []string, id string, suspect []string) (bad, missing []string, err error) {
	fs, err := m.pick(ctx, env, id, trialFiles)
	if err != nil {
		return nil, nil, err
	}
	fs = slices.DeleteFunc(fs, func(f string) bool { return slices.Contains(suspect, f) })
	var first error
	for i, f := range slices.Concat(suspect, fs) {
		if len(bad) >= trialFiles {
			break
		}
		same, err := m.tryFile(ctx, env, id, f)
		var r *ResticError
		switch code := ErrorCode(err); {
		case err == nil && same:
			continue
		case err == nil:
			err = failed(FailMismatch, "%s came back different", strings.TrimPrefix(f, sourceRoot))
		// Before the code: the text has the name of the file in it.
		case errors.As(err, &r) && strings.Contains(r.Text, "not found in snapshot"):
			if i < len(suspect) {
				missing = append(missing, f)
			} else {
				m.log().Warn("the trial did not find a file it was told of", "file", f)
			}
			continue
		case code == FailDamaged:
		default:
			return bad, missing, err
		}
		bad = append(bad, f)
		if first == nil {
			first = err
		}
	}
	return bad, missing, first
}

// tryFile: f comes back from the copy as it is in the source.
func (m *Manager) tryFile(ctx context.Context, env []string, id, f string) (bool, error) {
	h := sha256.New()
	if err := m.Restic(ctx, env, h, "dump", id, f); err != nil {
		return false, err
	}
	// Personal folders are live: a file may have changed since.
	if strings.HasPrefix(f, path.Join(sourceRoot, SourceUsers)+"/") {
		return true, nil
	}
	in, err := os.Open(f)
	if err != nil {
		return false, err
	}
	defer in.Close()
	w := sha256.New()
	if _, err := io.Copy(w, in); err != nil {
		return false, err
	}
	return string(h.Sum(nil)) == string(w.Sum(nil)), nil
}

// mountSources makes a snapshot of every subvolume of t for this job alone
// (the cleaning of versions does not know it) and mounts them read-only at
// their fixed places, in the job's own mount namespace.
func (m *Manager) mountSources(ctx context.Context, t Target) (done func(), err error) {
	var undo []func()
	done = func() {
		for _, f := range slices.Backward(undo) {
			f()
		}
	}
	clean := context.WithoutCancel(ctx)
	bind := func(from, name string) error {
		at := filepath.Join(sourceRoot, name)
		if err := os.MkdirAll(at, 0o700); err != nil {
			return err
		}
		if _, err := m.run(ctx, "mount", "-o", "bind,ro", from, at); err != nil {
			return err
		}
		undo = append(undo, func() { _, _ = m.run(clean, "umount", at) })
		return nil
	}
	if err := m.sweepBackup(ctx, t.ID); err != nil {
		return done, err
	}
	sys := filepath.Join(m.RunDir, "system")
	if err := m.writeManifest(sys); err != nil {
		return done, err
	}
	if err := bind(sys, systemSource); err != nil {
		return done, err
	}
	for _, s := range t.Sources {
		if s == SourceUsers {
			if err := bind(m.Users, SourceUsers); err != nil {
				return done, err
			}
			continue
		}
		if s == SourceServer {
			stage := m.mediaStage(t.ID)
			undo = append(undo, func() { _ = os.RemoveAll(stage) })
			if err := m.copyMediaServer(ctx, stage); err != nil {
				return done, err
			}
			if err := bind(stage, SourceServer); err != nil {
				return done, err
			}
			continue
		}
		pool, sv, _ := strings.Cut(s, "/")
		if !slices.Contains(m.Sources(), s) {
			return done, failed(FailOther, "pool %q is not there", pool)
		}
		top := filepath.Join(m.Snapshots.Paths.Pools, pool)
		if storage.ReadOnly(top) {
			// A disk is missing (BUG-421): the copy matters most now, and nothing
			// can change the files under it.
			if err := bind(filepath.Join(top, sv), s); err != nil {
				return done, err
			}
			continue
		}
		tmp := filepath.Join(top, "snapshots", ".backup-"+t.ID+"-"+sv)
		if err := os.MkdirAll(filepath.Dir(tmp), 0o755); err != nil {
			return done, err
		}
		if _, err := m.run(ctx, "btrfs", "filesystem", "sync", top); err != nil {
			return done, err
		}
		if _, err := m.run(ctx, "btrfs", "subvolume", "snapshot", "-r", filepath.Join(top, sv), tmp); err != nil {
			return done, err
		}
		undo = append(undo, func() { _, _ = m.run(clean, "btrfs", "subvolume", "delete", tmp) })
		if err := bind(tmp, s); err != nil {
			return done, err
		}
	}
	return done, nil
}

func (m *Manager) writeManifest(dir string) error {
	mf, err := m.accounts()
	if err != nil {
		return err
	}
	mf.Host = m.NASName()
	if s, err := samba.LoadSettings(samba.SettingsPath); err == nil {
		mf.Shares = &s
	}
	for _, s := range m.Snapshots.List() {
		if !slices.Contains(mf.Pools, s.Pool) {
			mf.Pools = append(mf.Pools, s.Pool)
		}
	}
	return writeSecret(filepath.Join(dir, "manifest.json"), mf)
}

var leftRE = regexp.MustCompile(`^\.(backup|restore)-([a-z0-9]{10})(-[a-z]+)?$`)

// readOnly: f lies on a pool that lacks a disk; it is deleted when the disk is
// there again (BUG-421).
func (m *Manager) readOnly(f string) bool {
	rel, err := filepath.Rel(m.Snapshots.Paths.Pools, f)
	if err != nil {
		return false
	}
	pool, _, _ := strings.Cut(rel, "/")
	return pool != ".." && storage.ReadOnly(filepath.Join(m.Snapshots.Paths.Pools, pool))
}

// sweepBackup deletes the snapshots a cut off job of target id left; its
// place is locked.
func (m *Manager) sweepBackup(ctx context.Context, id string) error {
	fs, _ := filepath.Glob(filepath.Join(m.Snapshots.Paths.Pools, "*", "snapshots", ".backup-"+id+"-*"))
	var errs []error
	for _, f := range fs {
		if m.readOnly(f) {
			continue
		}
		m.log().Warn("left by a job that was cut off", "path", f)
		_, err := m.run(ctx, "btrfs", "subvolume", "delete", f)
		errs = append(errs, err)
	}
	return errors.Join(errs...)
}

// restoring: restore id is under way. Asked for each folder when it is about
// to go: deleting the others may have taken minutes, and a restore is written
// down before it makes its folder.
func (m *Manager) restoring(id string) bool {
	var r Restore
	err := readJSON(m.file("restores", id+".json"), &r)
	return err == nil && (r.State == "running" || r.State == "queued")
}

// sweep deletes what jobs and restores that were cut off left on the pools
// and beside the personal folders: a restore can be as big as all the files,
// and a snapshot holds what is deleted since. Also after the target is gone.
func (m *Manager) sweep(ctx context.Context) error {
	var errs []error
	pools := m.Snapshots.Paths.Pools
	for _, glob := range []string{filepath.Join(pools, "*", "snapshots", ".backup-*"), filepath.Join(pools, "*", ".restore-*"), filepath.Join(filepath.Dir(m.Users), ".restore-*"), m.mediaLeft()} {
		fs, _ := filepath.Glob(glob)
		for _, f := range fs {
			x := leftRE.FindStringSubmatch(filepath.Base(f))
			if x == nil || m.readOnly(f) {
				continue
			}
			var err error
			switch {
			case x[1] == "backup":
				if err = m.locked(ctx, x[2], func() error { return m.sweepBackup(ctx, x[2]) }); errors.Is(err, ErrBusy) {
					continue // its job is running
				}
			case m.restoring(x[2]):
				continue
			case strings.HasPrefix(f, pools+"/"):
				m.log().Warn("left by a restore that was cut off", "path", f)
				_, err = m.run(ctx, "btrfs", "subvolume", "delete", f)
			default:
				m.log().Warn("left by a restore that was cut off", "path", f)
				err = os.RemoveAll(f)
			}
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}

// Tick starts what is due (alpha-backups.timer, every 15 minutes) and tells
// about jobs that were cut off, copies that are too old and keys nobody wrote
// down. It waits for no job: the first copy may take days.
func (m *Manager) Tick(ctx context.Context) error {
	var errs []error
	believed := m.Snapshots.ClockOK(ctx)
	active := func(unit string) bool {
		out, _ := m.run(ctx, "systemctl", "show", "-p", "ActiveState", "--value", unit)
		s := strings.TrimSpace(out)
		return s == "active" || s == "activating" || s == "deactivating"
	}
	for _, r := range m.Restores() {
		if !m.restoring(r.ID) || active(restoreUnit(r.ID)) {
			continue
		}
		// One that was asked for this moment has no unit yet, and one that ran
		// may have ended since it was read.
		if age := m.now().Sub(r.Started); r.State == "queued" && age >= 0 && age < time.Minute || !m.restoring(r.ID) {
			continue
		}
		m.endRestore(&r, failed(FailStopped, "the restore was cut off"))
	}
	errs = append(errs, m.sweep(ctx))
	for _, t := range m.Targets() {
		st, now, working := m.status(t.ID), m.now(), active(jobUnit(t.ID))
		if st.Running && !working {
			// Read again: it may have ended this moment.
			if st = m.status(t.ID); st.Running {
				st.Running = false
				m.finish(t, &st, failed(FailStopped, "the job was cut off"))
				errs = append(errs, m.saveStatus(t.ID, st))
			}
		}
		if !believed {
			continue
		}
		waits := t.Created
		if t.Pending != nil {
			waits = t.Pending.Since
		}
		if (!t.Confirmed || t.Pending != nil) && now.Sub(waits) > 24*time.Hour {
			m.raise("key:"+t.ID, notify.CodeBackupKeyWaits, notify.Warning, map[string]string{"name": t.Name, "id": t.ID})
		}
		if !working && t.Due(st, now) && (t.Kind != KindUSB || m.present(t.Disk)) {
			if _, err := m.run(ctx, "systemctl", "start", "--no-block", jobUnit(t.ID)); err != nil {
				errs = append(errs, err)
			} else {
				continue // whether it helped is seen the next time
			}
		}
		if t.Stale(st, now) {
			last := "—"
			if s := st.known(now).Success; !s.IsZero() {
				last = s.Local().Format("2006-01-02")
			}
			m.raise("stale:"+t.ID, notify.CodeBackupStale, notify.Critical, map[string]string{"name": t.Name, "id": t.ID, "last": last})
		}
	}
	return errors.Join(errs...)
}

// --- restoring -------------------------------------------------------------------------

func (m *Manager) endRestore(r *Restore, err error) {
	r.Finished, r.State, r.Percent = m.now().UTC().Truncate(time.Second), "done", 1
	if err != nil {
		r.State, r.Error, r.Details = "failed", ErrorCode(err), snapshotsShort(err)
		m.raise("restore:"+r.ID, notify.CodeRestoreFailed, notify.Critical, map[string]string{"name": r.Name, "error": r.Details, "reason": r.Error})
		m.log().Error("restore failed", "id", r.ID, "err", err)
	} else {
		m.raise("restore:"+r.ID, notify.CodeRestoreDone, notify.Info, map[string]string{"name": r.Name, "files": strconv.Itoa(r.Files), "where": r.Where})
		m.log().Info("restored from a backup", "id", r.ID, "files", r.Files)
	}
	if e := m.saveRestore(*r); e != nil {
		m.log().Error("restore state", "err", e)
	}
}

// RestoreJob does a queued restore (alpha-restore@<id>.service).
func (m *Manager) RestoreJob(ctx context.Context, id string) error {
	if !ValidID(id) {
		return invalid("bad id")
	}
	var r Restore
	if err := readJSON(m.file("restores", id+".json"), &r); err != nil {
		return err
	}
	if r.State != "queued" {
		return nil
	}
	return m.flock(ctx, r.Target, snapshots.Forever, func() error {
		r.State = "running"
		if err := m.saveRestore(r); err != nil {
			return err
		}
		t, err := m.Target(r.Target)
		if err == nil {
			err = m.open(ctx, t, func(ctx context.Context, env []string) error { return m.restore(ctx, env, &r) })
		}
		_ = os.Remove(filepath.Join(m.RunDir, "progress-"+id))
		m.endRestore(&r, err)
		return err
	})
}

// restore brings the files into a folder nobody else can reach first: restic
// writes as root and would follow a link planted among live files. Then they
// are moved in by reflink through os.Root, their owners matched by name.
func (m *Manager) restore(ctx context.Context, env []string, r *Restore) error {
	if r.Source == SourceServer {
		return m.restoreMediaServer(ctx, env, r)
	}
	mf, err := m.manifest(ctx, env, r.Copy)
	if err != nil {
		return err
	}
	here, err := m.accounts()
	if err != nil {
		return err
	}
	live, stage := m.Users, filepath.Join(filepath.Dir(m.Users), ".restore-"+r.ID)
	clean := context.WithoutCancel(ctx)
	if r.Source == SourceUsers {
		if err := os.Mkdir(stage, 0o700); err != nil {
			return err
		}
		defer os.RemoveAll(stage)
	} else {
		if !slices.Contains(m.Sources(), r.Pool+"/"+r.Subvolume) {
			return failed(FailOther, "pool %q is not there", r.Pool)
		}
		top := filepath.Join(m.Snapshots.Paths.Pools, r.Pool)
		live, stage = filepath.Join(top, r.Subvolume), filepath.Join(top, ".restore-"+r.ID)
		if _, err := m.run(ctx, "btrfs", "subvolume", "create", stage); err != nil {
			return err
		}
		if err := os.Chmod(stage, 0o700); err != nil {
			return err
		}
		defer func() { _, _ = m.run(clean, "btrfs", "subvolume", "delete", stage) }()
	}
	files := filepath.Join(stage, "files")
	err = m.Restic(ctx, env, &lines{f: func(b []byte) {
		var j struct {
			Percent float64 `json:"percent_done"`
		}
		if json.Unmarshal(b, &j) == nil && j.Percent > 0 {
			m.progress(r.ID, "restore", j.Percent*0.95)
		}
	}}, "restore", r.Copy+":"+path.Join(sourceRoot, r.Source), "--target", files, "--sparse", "--json")
	if err != nil {
		return err
	}
	from, err := os.OpenRoot(files)
	if err != nil {
		return err
	}
	defer from.Close()
	to, err := os.OpenRoot(live)
	if err != nil {
		return err
	}
	defer to.Close()
	fi, err := to.Stat(".")
	if err != nil {
		return err
	}
	_, group := ownerOf(fi)
	c := &snapshots.Copier{From: from, To: to, Owner: ownerMap(mf, here, group)}
	stamp := "restored-" + m.now().Local().Format("2006-01-02")
	r.Where = live
	if r.Source == SourceUsers {
		es, err := os.ReadDir(files)
		if err != nil {
			return err
		}
		for _, e := range es {
			if _, err := place(ctx, c, e.Name(), stamp); err != nil {
				return err
			}
		}
	} else {
		at, err := place(ctx, c, ".", stamp)
		if err != nil {
			return err
		}
		r.Where = filepath.Join(live, at)
	}
	r.Files = c.Files
	return nil
}

// ownerMap: users and groups of the copy by their names here. Unknown ones
// become root and the folder's group, never somebody else with that number.
func ownerMap(from, here Manifest, group int) func(int, int) (int, int) {
	uids, gids := map[int]int{0: 0}, map[int]int{0: 0}
	for n, id := range from.Users {
		if to, ok := here.Users[n]; ok {
			uids[id] = to
		}
	}
	for n, id := range from.Groups {
		if to, ok := here.Groups[n]; ok {
			gids[id] = to
		}
	}
	return func(u, g int) (int, int) {
		uid := uids[u]
		gid, ok := gids[g]
		if !ok {
			gid = group
		}
		return uid, gid
	}
}

// place the folder dir: as it was when there is nothing in its place, else
// in a folder of its own beside what is there. Returns where.
func place(ctx context.Context, c *snapshots.Copier, dir, stamp string) (string, error) {
	fi, err := c.From.Lstat(dir)
	if err != nil {
		return "", err
	}
	if _, err := c.To.Lstat(dir); err != nil {
		return dir, c.Copy(ctx, dir, dir)
	}
	if !fi.IsDir() {
		folder, name := path.Split(dir)
		at := folder + snapshots.Fit(name, "."+stamp)
		for i := 2; exists(c.To, at); i++ {
			at = folder + snapshots.Fit(name, "."+stamp+"-"+strconv.Itoa(i))
		}
		return at, c.Copy(ctx, dir, at)
	}
	there, err := entries(c.To, dir)
	if err != nil {
		return "", err
	}
	if len(there) == 0 {
		names, err := entries(c.From, dir)
		if err != nil {
			return "", err
		}
		for _, n := range names {
			if err := c.Copy(ctx, path.Join(dir, n), path.Join(dir, n)); err != nil {
				return "", err
			}
		}
		return dir, nil
	}
	at := path.Join(dir, stamp)
	for i := 2; exists(c.To, at); i++ {
		at = path.Join(dir, stamp+"-"+strconv.Itoa(i))
	}
	return at, c.Copy(ctx, dir, at)
}

func exists(r *os.Root, name string) bool { _, err := r.Lstat(name); return err == nil }

func entries(r *os.Root, dir string) ([]string, error) {
	d, err := r.Open(dir)
	if err != nil {
		return nil, err
	}
	defer d.Close()
	ns, err := d.Readdirnames(-1)
	return slices.DeleteFunc(ns, func(n string) bool { return n == ".snapshots" }), err
}

func ownerOf(fi os.FileInfo) (int, int) {
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, 0
	}
	return int(st.Uid), int(st.Gid)
}
