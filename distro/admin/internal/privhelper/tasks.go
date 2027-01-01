// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"errors"
	"strings"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

func (h *Helper) history() *tasks.Store {
	if h.Tasks != nil {
		return h.Tasks
	}
	return tasks.Default()
}

// appTasks: what a phase of an app is called in the history.
var appTasks = map[string]string{apps.PhaseInstalling: "app_install", apps.PhaseUpdating: "app_update", apps.PhaseUndoing: "app_undo",
	apps.PhaseMoving: "app_move", apps.PhaseRemoving: "app_remove"}

func libraryTask(m LibraryMove) tasks.Task {
	return tasks.Task{Kind: "library_move", Object: m.Title, User: m.By}
}

func (h *Helper) history() *tasks.Store {
	if h.Tasks != nil {
		return h.Tasks
	}
	return tasks.Default()
}

// RunJob does the job name with id as a task of the history (DIST-066). Jobs
// that only look around or tidy up every hour are not in it.
func (h *Helper) RunJob(ctx context.Context, name, id string, f func(context.Context) error) error {
	t, key := tasks.Task{Object: id}, name+"/"+id
	var progress func(context.Context) float64
	switch name {
	case "backup":
		m := h.BackupManager(ctx)
		v, err := m.Target(id)
		if err != nil {
			return f(ctx)
		}
		t.Kind, t.Object, t.CanStop = "backup", v.Name, true
		progress = func(context.Context) float64 { return m.Progress(id) }
		job := f
		f = func(ctx context.Context) error {
			err := job(ctx)
			if backup.ErrorCode(err) == backup.FailCanceled {
				return errors.Join(err, tasks.ErrStopped)
			}
			return err
		}
	case "restore":
		m := h.BackupManager(ctx)
		t.Kind, t.Object, key = "restore", "", "restore"
		for _, r := range m.Restores() {
			if r.ID == id {
				t.Object = r.Name
			}
		}
		progress = func(context.Context) float64 { return m.Progress(id) }
	case "move-library":
		m, err := h.loadLibraryMove()
		if err != nil || m == nil || m.ID != id || m.Phase != PhaseCopying {
			return f(ctx) // erasing the old files is no work of its own
		}
		t, key = libraryTask(*m), ""
		progress = func(context.Context) float64 { return h.moved(m.progressName()) }
		job := f
		f = func(ctx context.Context) error {
			err := job(ctx)
			if now, e := h.loadLibraryMove(); ctx.Err() != nil && e == nil && (now == nil || now.ID != id || now.Phase != PhaseCopying) {
				return errors.Join(err, tasks.ErrStopped) // given up by a person
			}
			return err
		}
	case apps.Jobs:
		m, err := h.Apps()
		if err != nil {
			return f(ctx)
		}
		a, err := m.Load(id)
		if err != nil || a.Phase == "" {
			return f(ctx)
		}
		t.Kind, t.Object, key = appTasks[a.Phase], a.Title, "app/"+id
		if a.Phase == apps.PhaseInstalling {
			if a.Was != nil {
				t.Kind = "app_change"
			} else {
				key = "app-new" // it had no id when it was asked for
			}
		}
		progress = func(context.Context) float64 {
			if a, err := m.Load(id); err == nil && a.Of > 0 {
				return float64(a.Done) / float64(a.Of)
			}
			return -1
		}
		job, phase := f, a.Phase
		f = func(ctx context.Context) error {
			err := job(ctx)
			if now, e := m.Load(id); ctx.Err() != nil && (e != nil || now.Phase != phase) {
				return errors.Join(err, tasks.ErrStopped) // canceled, or something else was asked for
			}
			return err
		}
	case "move-folder":
		t.Kind, t.Object, t.CanStop = "folder_move", "", true
		if s, i, err := h.folderByID(id); err == nil && i >= 0 {
			t.Object = s.Folders[i].Name
		}
		progress = func(context.Context) float64 { return h.moved(id) }
	case "change-pool":
		t.Kind = "pool_change"
		progress = func(ctx context.Context) float64 { return storage.ChangeProgress(ctx, h.Run, h.Storage, id) }
	case "archive-" + archive.JobNightly, "archive-" + archive.JobSync, "archive-" + archive.JobSyncAnyway, "archive-" + archive.JobRestore:
		t.Kind, key = "archive_sync", "archive/"+id
		if strings.HasSuffix(name, archive.JobRestore) {
			t.Kind = "archive_restore"
		}
		progress = func(context.Context) float64 { return h.archives().Progress(id) }
	default:
		return f(ctx)
	}
	return h.history().Run(ctx, key, t, progress, f)
}
