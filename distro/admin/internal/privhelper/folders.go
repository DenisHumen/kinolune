// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/files"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// Operations on the shared folders people make (DIST-047).
const (
	OpFolderCreate = "folder_create"
	// OpFolderSet changes the name, the access, the trash and the versions.
	OpFolderSet = "folder_set"
	// OpFolderMove starts moving the files to another pool.
	OpFolderMove = "folder_move"
	// OpFolderDelete takes the folder off the network; with Erase its files
	// go too, which needs an administrator's password.
	OpFolderDelete = "folder_delete"
)

// FolderOps are done by the storage helper: they need the pools and more time
// than a change of the settings.
var FolderOps = []string{OpFolderCreate, OpFolderSet, OpFolderMove, OpFolderDelete}

const (
	erasePrefix  = ".erase-"  // files on their way out, no longer shared
	movingPrefix = ".moving-" // the copy that a move is making, by folder id
	trashAge     = 30 * 24 * time.Hour
	moveSpare    = 1 << 30 // must be left on the pool after a move
	maxFolders   = 100
)

// FolderState is what the settings do not tell about a folder.
type FolderState struct {
	// Away: the pool is not mounted, or the files are not on it.
	Away bool `json:"away,omitempty"`
	// Moved: share of a running move done, 0–1.
	Moved float64 `json:"moved,omitempty"`
}

// eraseName is new every time: the same folder may be moved again soon.
func eraseName() string {
	var b [6]byte
	_, _ = rand.Read(b[:])
	return erasePrefix + hex.EncodeToString(b[:])
}

func folderUnit(id string) string { return "kinolune-folder-" + id + ".service" }

func (h *Helper) sharesDir(pool string) string {
	return filepath.Join(h.Storage.Pools, pool, samba.FoldersDir)
}

func (h *Helper) progressFile(id string) string {
	return filepath.Join(filepath.Dir(h.Paths.Lock), "folder-"+id+".json")
}

// moved of the files of a folder, 0–1; -1: not known.
func (h *Helper) moved(id string) float64 {
	var st FolderState
	b, err := os.ReadFile(h.progressFile(id))
	if err != nil || json.Unmarshal(b, &st) != nil {
		return -1
	}
	return st.Moved
}

func (h *Helper) usage(dir string) (size, free uint64, mounted bool) {
	if h.Usage != nil {
		return h.Usage(dir)
	}
	return storage.Usage(dir)
}

// folderStates by id.
func (h *Helper) folderStates(s samba.Settings) map[string]FolderState {
	out := map[string]FolderState{}
	for _, f := range s.Folders {
		var st FolderState
		_, _, mounted := h.usage(filepath.Join(h.Storage.Pools, f.Pool))
		if fi, err := os.Lstat(f.Path(h.Storage.Pools)); !mounted || err != nil || !fi.IsDir() {
			st.Away = true
		}
		if f.Busy() {
			if b, err := os.ReadFile(h.progressFile(f.ID)); err == nil {
				_ = json.Unmarshal(b, &st)
			}
		}
		out[f.ID] = st
	}
	return out
}

// folderOp does one of the operations above and returns the new settings.
func (h *Helper) folderOp(ctx context.Context, req Request) (Response, error) {
	if req.Folder == nil {
		return Response{}, fail(CodeBadRequest, "folder missing")
	}
	if req.Op == OpFolderCreate || req.Op == OpFolderMove {
		// Before the lock of the users: it may wait for the versions.
		if err := h.poolReady(ctx, req.Folder.Pool); err != nil {
			return Response{}, err
		}
	}
	var s samba.Settings
	err := h.locked(func() (err error) {
		if s, err = samba.LoadSettings(h.Paths.Settings); err != nil {
			return err
		}
		if req.Op == OpFolderCreate {
			return h.createFolder(ctx, &s, *req.Folder, req.Adopt)
		}
		i := slices.IndexFunc(s.Folders, func(f samba.Folder) bool { return f.ID == req.Folder.ID })
		if i < 0 {
			return fail(CodeNotFound, "no such folder")
		}
		if s.Folders[i].MoveTo != "" || req.Op == OpFolderMove && s.Folders[i].Busy() {
			return fail(CodeConflict, "moving")
		}
		switch req.Op {
		case OpFolderSet:
			return h.setFolder(ctx, &s, i, *req.Folder)
		case OpFolderMove:
			return h.moveFolder(ctx, &s, i, req.Folder.Pool)
		}
		return h.deleteFolder(ctx, &s, i, req.Erase)
	})
	if err != nil {
		return Response{}, err
	}
	return Response{Settings: &s, FolderStates: h.folderStates(s)}, nil
}

func (h *Helper) checkFolder(s samba.Settings, f samba.Folder) error {
	accts, members, err := h.humans()
	if err != nil {
		return err
	}
	if err := f.Check(func(name string) bool {
		return inAny(members, samba.NASGroups, name) && slices.ContainsFunc(accts, func(a account) bool { return a.name == name })
	}); err != nil {
		if errors.Is(err, samba.ErrName) {
			return fail(CodeBadRequest, "name")
		}
		return fail(CodeBadRequest, "%v", err)
	}
	for _, x := range s.Folders {
		if x.ID != f.ID && strings.EqualFold(x.Name, f.Name) {
			return fail(CodeConflict, "name_taken")
		}
	}
	return nil
}

// poolReady: a known pool, mounted, with the subvolume of the folders.
func (h *Helper) poolReady(ctx context.Context, pool string) error {
	if !slices.ContainsFunc(storage.List(h.Storage), func(p storage.Pool) bool { return p.Name == pool }) {
		return fail(CodeNotFound, "no pool %q", pool)
	}
	if _, _, mounted := h.usage(filepath.Join(h.Storage.Pools, pool)); !mounted {
		return fail(CodeConflict, "pool_away")
	}
	if _, err := os.Lstat(h.sharesDir(pool)); err == nil {
		return nil
	}
	// A pool of an earlier version.
	m := h.SnapshotManager(ctx)
	return m.Locked(ctx, func() error { return m.Ensure(ctx, pool) })
}

// freeDir is the first free name for the files in shares, beginning with name.
func freeDir(s samba.Settings, root *os.Root, pool, name string, adopt bool) (dir string, exists bool, err error) {
	for n := 1; n < 1000; n++ {
		dir = name
		if n > 1 {
			dir = fmt.Sprintf("%s-%d", name, n)
		}
		if slices.ContainsFunc(s.Folders, func(f samba.Folder) bool { return f.Pool == pool && strings.EqualFold(f.Dir, dir) }) {
			continue
		}
		fi, err := root.Lstat(dir)
		if errors.Is(err, fs.ErrNotExist) {
			return dir, false, nil
		}
		if err != nil {
			return "", false, err
		}
		if adopt && fi.IsDir() {
			return dir, true, nil
		}
		if n == 1 {
			return dir, true, fail(CodeConflict, "files_there")
		}
	}
	return "", false, fail(CodeConflict, "name_taken")
}

func (h *Helper) createFolder(ctx context.Context, s *samba.Settings, f samba.Folder, adopt bool) error {
	var b [6]byte
	_, _ = rand.Read(b[:])
	f = f.Settled()
	f.ID, f.Dir = hex.EncodeToString(b[:]), ""
	if err := h.checkFolder(*s, f); err != nil {
		return err
	}
	if len(s.Folders) >= maxFolders {
		return fail(CodeConflict, "too_many")
	}
	root, err := os.OpenRoot(h.sharesDir(f.Pool))
	if err != nil {
		return err
	}
	defer root.Close()
	dir, exists, err := freeDir(*s, root, f.Pool, f.Name, adopt)
	if err != nil {
		return err
	}
	f.Dir = dir
	if !exists {
		if err := h.sharedDir(root, dir); err != nil {
			return err
		}
	}
	if err := h.trashDir(root, f); err != nil {
		return err
	}
	old := *s
	s.Folders = append(slices.Clone(s.Folders), f)
	if err := h.applySharing(ctx, old, *s); err != nil {
		if !exists {
			_ = root.RemoveAll(dir) // just made, empty
		}
		return err
	}
	h.log().Info("shared folder made", "name", f.Name, "pool", f.Pool)
	return nil
}

// sharedDir makes a folder for the NAS users: Samba decides who comes in.
func (h *Helper) sharedDir(root *os.Root, dir string) error {
	gid, err := h.groupID(samba.UsersGroup)
	if err != nil {
		return err
	}
	if err := root.Mkdir(dir, 0o700); err != nil {
		return err
	}
	if err := h.chown(root, dir, gid); err != nil {
		return err
	}
	return root.Chmod(dir, 0o770|fs.ModeSetgid)
}

func (h *Helper) chown(root *os.Root, dir string, gid int) error {
	if h.Chown != nil {
		return h.Chown(dir, 0, gid)
	}
	return root.Lchown(dir, 0, gid)
}

// trashDir: the folder of the trash is there before the first user deletes a
// file: made by Samba it would belong to that user, closed to the others.
func (h *Helper) trashDir(root *os.Root, f samba.Folder) error {
	if !f.Trash {
		return nil
	}
	at := path.Join(f.Dir, samba.Trash)
	if fi, err := root.Lstat(at); err == nil && fi.IsDir() {
		return nil
	} else if err == nil {
		return fail(CodeConflict, "trash_name")
	}
	return h.sharedDir(root, at)
}

func (h *Helper) groupID(name string) (int, error) {
	recs, err := readColon(h.Paths.Group)
	if err != nil {
		return 0, err
	}
	for _, r := range recs {
		if len(r) > 2 && r[0] == name {
			return strconv.Atoi(r[2])
		}
	}
	return 0, fmt.Errorf("no group %s", name)
}

func (h *Helper) setFolder(ctx context.Context, s *samba.Settings, i int, to samba.Folder) error {
	was := s.Folders[i]
	f := was
	f.Name, f.Everyone, f.People, f.Trash, f.Versions, f.MoveError = to.Name, to.Everyone, to.People, to.Trash, to.Versions, ""
	if err := h.checkFolder(*s, f); err != nil {
		return err
	}
	if f.Trash {
		root, err := os.OpenRoot(h.sharesDir(f.Pool))
		if err != nil {
			return fail(CodeConflict, "pool_away")
		}
		defer root.Close()
		if err := h.trashDir(root, f); err != nil {
			return err
		}
	}
	return h.changeFolder(ctx, s, i, f)
}

// changeFolder puts f in place of folder i. Connections opened under the old
// rules end, clients connect again by themselves.
func (h *Helper) changeFolder(ctx context.Context, s *samba.Settings, i int, f samba.Folder) error {
	old, was := *s, s.Folders[i]
	s.Folders = slices.Clone(s.Folders)
	s.Folders[i] = f
	if err := h.applySharing(ctx, old, *s); err != nil {
		return err
	}
	h.closeShare(ctx, was.Name)
	return nil
}

func (h *Helper) closeShare(ctx context.Context, name string) {
	if _, err := h.Run.Run(ctx, "", "smbcontrol", "smbd", "close-share", name); err != nil {
		h.log().Warn("closing a share (smbd not running?)", "share", name, "err", err)
	}
}

func (h *Helper) moveFolder(ctx context.Context, s *samba.Settings, i int, pool string) error {
	f := s.Folders[i]
	if pool == f.Pool {
		return fail(CodeBadRequest, "the folder is on this pool")
	}
	if _, _, mounted := h.usage(filepath.Join(h.Storage.Pools, f.Pool)); !mounted {
		return fail(CodeConflict, "pool_away")
	}
	now := time.Now().UTC()
	f.MoveTo, f.MoveSince, f.MoveError = pool, &now, ""
	if err := h.changeFolder(ctx, s, i, f); err != nil {
		return err
	}
	_ = os.Remove(h.progressFile(f.ID))
	if err := h.startMove(ctx, f.ID); err != nil {
		f = f.Settled()
		f.MoveError = "failed"
		_ = h.changeFolder(ctx, s, i, f)
		return err
	}
	h.log().Info("shared folder is being moved", "name", f.Name, "from", f.Pool, "to", pool)
	return nil
}

func (h *Helper) startMove(ctx context.Context, id string) error {
	return h.background(ctx, folderUnit(id), "Kinolune OS: moving a shared folder", "move-folder", id)
}

// background runs a job of this program in a unit of its own: hours, not the
// two minutes of a request.
func (h *Helper) background(ctx context.Context, unit, description string, args ...string) error {
	_, _ = h.Run.Run(ctx, "", "systemctl", "reset-failed", unit)
	_, err := h.Run.Run(ctx, "", "systemd-run", append([]string{"--no-block", "--collect", "--unit=" + unit,
		"--property=IOSchedulingClass=idle", "--property=Nice=10", "--description=" + description, "/usr/libexec/alpha/alpha-admin-priv"}, args...)...)
	return err
}

func (h *Helper) deleteFolder(ctx context.Context, s *samba.Settings, i int, erase bool) error {
	f, old := s.Folders[i], *s
	// The files first, while the share still tells where they are.
	var root *os.Root
	if erase {
		var err error
		if _, _, mounted := h.usage(filepath.Join(h.Storage.Pools, f.Pool)); !mounted {
			return fail(CodeConflict, "pool_away")
		}
		if root, err = os.OpenRoot(h.sharesDir(f.Pool)); err != nil {
			return fail(CodeConflict, "pool_away")
		}
		defer root.Close()
	}
	s.Folders = slices.Delete(slices.Clone(s.Folders), i, i+1)
	if err := h.applySharing(ctx, old, *s); err != nil {
		return err
	}
	h.closeShare(ctx, f.Name)
	h.log().Info("shared folder removed", "name", f.Name, "pool", f.Pool, "files_erased", erase)
	if !erase {
		return nil
	}
	if err := root.Rename(f.Dir, eraseName()); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	// The hourly run does it if this one does not start.
	if err := h.background(ctx, "kinolune-folder-erase-"+f.ID+".service", "Kinolune OS: erasing a removed folder", "tidy-folders"); err != nil {
		h.log().Warn("erasing in the background", "err", err)
	}
	return nil
}

// forgetUser takes a deleted user out of the folders: a later one with the
// same name must not get in. Under the users lock.
func (h *Helper) forgetUser(ctx context.Context, user string) error {
	old, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		return err
	}
	s := old
	s.Folders = slices.Clone(old.Folders)
	changed := false
	for i, f := range s.Folders {
		if _, ok := f.People[user]; !ok {
			continue
		}
		people := map[string]string{}
		for k, v := range f.People {
			if k != user {
				people[k] = v
			}
		}
		s.Folders[i].People, changed = people, true
	}
	if !changed {
		return nil
	}
	return h.applySharing(ctx, old, s)
}

// --- the job that moves the files -------------------------------------------------------

func (h *Helper) folderByID(id string) (samba.Settings, int, error) {
	s, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		return s, -1, err
	}
	return s, slices.IndexFunc(s.Folders, func(f samba.Folder) bool { return f.ID == id }), nil
}

// MoveFolder brings a folder to its new pool. People work in it while its files
// are copied, round after round; only for the last one, which finds little, it
// is closed for writing. Then the share is switched over, the old files go and
// the previous versions follow. Cut off anywhere it goes on from there: what is
// copied is not copied again, and until the switch the old files are the folder.
func (h *Helper) MoveFolder(ctx context.Context, id string) error {
	if !samba.ValidFolderID(id) {
		return errors.New("bad folder id")
	}
	s, i, err := h.folderByID(id)
	if err != nil {
		return err
	}
	if i < 0 || !s.Folders[i].Busy() {
		return nil
	}
	f := s.Folders[i]
	defer os.Remove(h.progressFile(id))
	// After a start of the machine the pools may come a little later.
	for end := h.now().Add(5 * time.Minute); ; {
		if !slices.ContainsFunc(storage.List(h.Storage), func(p storage.Pool) bool {
			_, _, mounted := h.usage(filepath.Join(h.Storage.Pools, p.Name))
			return f.Uses(p.Name) && !mounted
		}) {
			break
		}
		if h.now().After(end) {
			return errors.New("a pool is not mounted, the move waits")
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(5 * time.Second):
		}
	}
	if f.MoveTo == "" {
		return h.carryVersions(ctx, f)
	}
	oldPool, oldDir, appsBack := f.Pool, f.Dir, func() {}
	f, err = h.copyFolder(ctx, f, func() (err error) {
		// Containers write past Samba: what they add after the last round would
		// be erased with the old files (BUG-925).
		appsBack, err = h.appsOffFolder(ctx, filepath.Join(h.sharesDir(oldPool), oldDir), movePatience)
		return err
	})
	stopped := errors.Is(context.Cause(ctx), tasks.ErrStopped)
	if ctx.Err() != nil && !stopped {
		return ctx.Err() // the machine goes down: it goes on after the start
	}
	late := context.WithoutCancel(ctx)
	why := ""
	switch {
	case stopped && err != nil:
		// A person changed their mind: the folder stays where it is.
		why = moveStopped
	case errors.Is(err, errNoRoom) || errors.Is(err, syscall.ENOSPC):
		why = "no_room"
	case err != nil:
		why = "failed"
	}
	e := h.locked(func() error { return h.finishMove(late, id, why) })
	if s, i, err := h.folderByID(id); err == nil && i >= 0 {
		h.tellApps(late, s.Folders[i])
	}
	appsBack()
	if e != nil {
		return errors.Join(err, e)
	}
	h.TidyFolders(late)
	if err != nil {
		return err
	}
	if s, i, err = h.folderByID(id); err != nil || i < 0 || s.Folders[i].Carry == nil {
		return err
	}
	return h.carryVersions(ctx, s.Folders[i])
}

// tellApps where a moved folder is now. They are stopped.
func (h *Helper) tellApps(ctx context.Context, f samba.Folder) {
	pool, dir, ok := strings.Cut(f.Was, "/")
	if !ok {
		return
	}
	m, err := h.Apps()
	if err != nil {
		h.log().Error("apps of a moved folder", "folder", f.Name, "err", err)
		return
	}
	m.FolderMoved(ctx, filepath.Join(h.sharesDir(pool), dir), f.Path(h.Storage.Pools))
	if _, err := h.editFolder(f.ID, func(x *samba.Folder) { x.Was = "" }); err != nil {
		h.log().Error("apps of a moved folder", "folder", f.Name, "err", err)
	}
}

// moveStopped by a person.
const moveStopped = "stopped"

var errNoRoom = errors.New("too little room on the new pool")

// progressOf a move: said at most once a second.
func (h *Helper) progressOf(id string, total int64) func(n int64) {
	var done int64
	var said time.Time
	return func(n int64) {
		done += n
		if now := time.Now(); now.Sub(said) > time.Second {
			said = now
			b, _ := json.Marshal(FolderState{Moved: min(float64(done)/float64(max(total, 1)), 0.99)})
			_ = samba.WriteAtomic(h.progressFile(id), b, 0o644)
		}
	}
}

// editFolder changes what is noted about a folder; the shares stay as they are.
func (h *Helper) editFolder(id string, change func(*samba.Folder)) (f samba.Folder, err error) {
	err = h.locked(func() error {
		s, i, err := h.folderByID(id)
		if err != nil {
			return err
		}
		if i < 0 {
			return errGone
		}
		change(&s.Folders[i])
		f = s.Folders[i]
		return samba.SaveSettings(h.Paths.Settings, s)
	})
	return f, err
}

var errGone = errors.New("the folder was removed meanwhile")

// openRounds while people work in the folder: the second one finds what was
// changed during the first, which may take hours.
const openRounds = 2

// copyFolder makes the copy on the new pool and puts it in its place there.
// appsOff is called before the folder is closed for writing.
func (h *Helper) copyFolder(ctx context.Context, f samba.Folder, appsOff func() error) (samba.Folder, error) {
	from, err := os.OpenRoot(h.sharesDir(f.Pool))
	if err != nil {
		return f, err
	}
	defer from.Close()
	to, err := os.OpenRoot(h.sharesDir(f.MoveTo))
	if err != nil {
		return f, err
	}
	defer to.Close()
	tmp := movingPrefix + f.ID
	if f.MoveDir != "" {
		// Cut off right before the switch: the copy is in its place already.
		if _, err := to.Lstat(tmp); errors.Is(err, fs.ErrNotExist) {
			if err := to.Rename(f.MoveDir, tmp); err != nil && !errors.Is(err, fs.ErrNotExist) {
				return f, err
			}
		}
	}
	err = h.copyRounds(ctx, from, to, &f, tmp, appsOff)
	if err != nil && (ctx.Err() == nil || errors.Is(context.Cause(ctx), tasks.ErrStopped)) {
		_ = to.RemoveAll(tmp)
	}
	return f, err
}

func (h *Helper) copyRounds(ctx context.Context, from, to *os.Root, f *samba.Folder, tmp string, appsOff func() error) error {
	since := time.Time{}
	if f.MoveSince != nil {
		since = *f.MoveSince
	}
	var need int64
	if err := fs.WalkDir(from.FS(), f.Dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if p != f.Dir && errors.Is(err, fs.ErrNotExist) {
				return nil // people work here
			}
			return err
		}
		if !d.Type().IsRegular() {
			return ctx.Err()
		}
		fi, err := d.Info()
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		if same, err := sameFile(from, to, p, tmp+strings.TrimPrefix(p, f.Dir), fi); err != nil || !same {
			need += fi.Size()
		}
		return ctx.Err()
	}); err != nil {
		return err
	}
	m := h.SnapshotManager(ctx)
	old := int64(0)
	if f.Versions {
		n, err := m.CarryNeeds(ctx, f.Pool, f.Dir)
		if err != nil {
			return err
		}
		old = n
	}
	if _, free, _ := h.usage(filepath.Join(h.Storage.Pools, f.MoveTo)); free < uint64(need)+uint64(old)+moveSpare {
		return errNoRoom
	}
	c := &snapshots.Copier{From: from, To: to, Progress: h.progressOf(f.ID, need)}
	none := func(string) bool { return false }
	round := func() (int, error) {
		at := time.Now()
		n, err := mirror(ctx, c, f.Dir, tmp, since, none)
		if err != nil {
			return n, err
		}
		// Noted: after a cut only what changed since then is looked at anew.
		since = at
		_, err = h.editFolder(f.ID, func(x *samba.Folder) { x.MoveSince = &at })
		return n, err
	}
	if !f.MoveClosed {
		for range openRounds {
			n, err := round()
			if err != nil {
				return err
			}
			if n == 0 {
				break
			}
		}
		if err := ctx.Err(); err != nil {
			return err
		}
	}
	if err := appsOff(); err != nil {
		return err
	}
	if !f.MoveClosed {
		if err := h.closeForMove(ctx, f, to, m); err != nil {
			return err
		}
	}
	// What was on its way to the disk when the folder was closed comes too.
	for range 10 {
		n, err := round()
		if err != nil {
			return err
		}
		if n == 0 {
			break
		}
	}
	if c.Skipped > 0 {
		h.log().Warn("special files were left out", "folder", f.Name)
	}
	// On the disks before the old ones go.
	if _, err := h.Run.Run(ctx, "", "btrfs", "filesystem", "sync", filepath.Join(h.Storage.Pools, f.MoveTo)); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if _, err := to.Lstat(f.MoveDir); !errors.Is(err, fs.ErrNotExist) {
		return errors.Join(errors.New("somebody took the place of the folder"), err)
	}
	if err := to.Rename(tmp, f.MoveDir); err != nil {
		return err
	}
	// Its name too: after a power cut the old files could be gone, and the copy
	// under a name that is erased (BUG-926).
	if _, err := h.Run.Run(ctx, "", "btrfs", "filesystem", "sync", filepath.Join(h.Storage.Pools, f.MoveTo)); err != nil {
		return errors.Join(err, to.Rename(f.MoveDir, tmp))
	}
	return nil
}

// closeForMove: from now on nobody writes, and the new place is chosen: a name
// that neither the files there nor the versions have.
func (h *Helper) closeForMove(ctx context.Context, f *samba.Folder, to *os.Root, m *snapshots.Manager) error {
	return h.locked(func() error {
		s, i, err := h.folderByID(f.ID)
		if err != nil {
			return err
		}
		if i < 0 {
			return errGone
		}
		x := s.Folders[i]
		for n := 1; ; n++ { // files of a folder removed earlier may be there
			x.MoveDir = x.Dir
			if n > 1 {
				x.MoveDir = fmt.Sprintf("%s-%d", x.Dir, n)
			}
			_, err := to.Lstat(x.MoveDir)
			if err != nil && !errors.Is(err, fs.ErrNotExist) {
				return err
			}
			if err != nil && !m.InVersions(x.MoveTo, x.MoveDir) {
				break
			}
		}
		x.MoveClosed = true
		*f = x
		return h.changeFolder(ctx, &s, i, x)
	})
}

// finishMove switches the share over, or leaves it where it is (why).
func (h *Helper) finishMove(ctx context.Context, id, why string) error {
	s, i, err := h.folderByID(id)
	if err != nil || i < 0 {
		return err
	}
	f := s.Folders[i]
	if why != "" {
		f = f.Settled()
		if why != moveStopped { // no error
			f.MoveError = why
		}
		h.log().Warn("shared folder not moved", "name", f.Name, "why", why)
		return h.changeFolder(ctx, &s, i, f)
	}
	from, err := os.OpenRoot(h.sharesDir(f.Pool))
	if err != nil {
		return err
	}
	defer from.Close()
	oldPool, oldDir, newPool, newDir := f.Pool, f.Dir, f.MoveTo, f.MoveDir
	f = f.Settled()
	f.Pool, f.Dir, f.Was = newPool, newDir, oldPool+"/"+oldDir
	if f.Versions {
		m := h.SnapshotManager(ctx)
		if last, fresh, err := m.CarryBegin(ctx, oldPool, oldDir, newPool); err != nil {
			// The files are whole; better here without their past than nowhere.
			h.log().Error("the previous versions stay on the old pool", "name", f.Name, "err", err)
		} else if last != "" {
			f.Carry = &samba.Carry{Pool: oldPool, Dir: oldDir, Last: last, Fresh: fresh}
		}
	}
	if err := h.changeFolder(ctx, &s, i, f); err != nil {
		return err
	}
	h.log().Info("shared folder moved", "name", f.Name, "pool", f.Pool)
	return from.Rename(oldDir, eraseName())
}

// carryVersions brings the previous versions after the folder. Stopped by a
// person, the rest of them stays on the old pool.
func (h *Helper) carryVersions(ctx context.Context, f samba.Folder) error {
	m, v := h.SnapshotManager(ctx), *f.Carry
	need, err := m.CarryNeeds(ctx, v.Pool, v.Dir)
	if err == nil {
		err = m.Carry(ctx, snapshots.Carrying{Folder: f.ID, From: v.Pool, FromDir: v.Dir, Last: v.Last, To: f.Pool, Dir: f.Dir, Fresh: v.Fresh, Before: v.Before,
			Progress: h.progressOf(f.ID, need),
			Done: func(before string) error {
				_, err := h.editFolder(f.ID, func(x *samba.Folder) {
					if x.Carry != nil {
						x.Carry.Before = before
					}
				})
				return err
			}})
	}
	if ctx.Err() != nil && !errors.Is(context.Cause(ctx), tasks.ErrStopped) {
		return ctx.Err()
	}
	if err != nil {
		h.log().Warn("previous versions left on the old pool", "name", f.Name, "err", err)
	}
	if _, e := h.editFolder(f.ID, func(x *samba.Folder) { x.Carry = nil }); e != nil && !errors.Is(e, errGone) {
		return errors.Join(err, e)
	}
	if errors.Is(err, errGone) {
		return nil
	}
	return err
}

// TidyFolders erases what removed and moved folders left, goes on with moves
// that a restart has cut off, and empties the trash of what is a month old.
func (h *Helper) TidyFolders(ctx context.Context) {
	s, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		h.log().Error("shared folders", "err", err)
		return
	}
	for _, f := range s.Folders {
		if !f.Busy() && f.Was == "" {
			continue
		}
		if out, _ := h.Run.Run(ctx, "", "systemctl", "show", "--property=ActiveState", "--value", folderUnit(f.ID)); strings.TrimSpace(out) == "inactive" {
			if pool, dir, ok := strings.Cut(f.Was, "/"); ok { // cut off right after the switch
				if back, err := h.appsOffFolder(ctx, filepath.Join(h.sharesDir(pool), dir), appPatience); err != nil {
					h.log().Warn("apps of a moved folder", "folder", f.Name, "err", err)
				} else {
					h.tellApps(ctx, f)
					back()
				}
			}
			if !f.Busy() {
				continue
			}
			if err := h.startMove(ctx, f.ID); err != nil {
				h.log().Error("a move does not go on", "folder", f.Name, "err", err)
			}
		}
	}
	var mountedPools []string
	defer func() { h.tidyLibraryMove(ctx, mountedPools) }()
	for _, p := range storage.List(h.Storage) {
		if _, _, mounted := h.usage(filepath.Join(h.Storage.Pools, p.Name)); !mounted {
			continue
		}
		mountedPools = append(mountedPools, p.Name)
		root, err := os.OpenRoot(h.sharesDir(p.Name))
		if err != nil {
			continue
		}
		names, _ := fs.ReadDir(root.FS(), ".")
		// Read after the names: a copy that has just begun is known then.
		if s, err = samba.LoadSettings(h.Paths.Settings); err != nil {
			root.Close()
			return
		}
		moving := map[string]bool{}
		for _, f := range s.Folders {
			if f.Busy() {
				moving[movingPrefix+f.ID] = true
			}
		}
		h.SnapshotManager(ctx).CarryTidy(ctx, p.Name, func(id string) bool { return moving[movingPrefix+id] })
		for _, e := range names {
			if n := e.Name(); strings.HasPrefix(n, erasePrefix) || strings.HasPrefix(n, movingPrefix) && !moving[n] {
				if err := root.RemoveAll(n); err != nil {
					h.log().Error("erasing", "pool", p.Name, "err", err)
				}
			}
		}
		for _, f := range s.Folders {
			if f.Pool == p.Name && f.MoveTo == "" {
				h.tidyTrash(ctx, filepath.Join(h.sharesDir(p.Name), f.Dir))
			}
		}
		root.Close()
	}
	h.tidyTrash(ctx, h.Paths.Media)
	// The films of each pool are a file system of their own in there.
	for _, p := range storage.List(h.Storage) {
		h.tidyTrash(ctx, filepath.Join(h.Paths.Media, p.Name))
	}
	people, _ := os.ReadDir(h.Paths.Users)
	for _, e := range people {
		if e.IsDir() {
			h.tidyTrash(ctx, filepath.Join(h.Paths.Users, e.Name()))
		}
	}
}

// keepTrash puts away what user threw into the trash of the shared places.
// Somebody added later with the same name has another number and could neither
// open that folder nor make their own (BUG-895). The month goes on counting.
func (h *Helper) keepTrash(user, as string) {
	places := []string{h.Paths.Media}
	for _, p := range storage.List(h.Storage) {
		places = append(places, filepath.Join(h.Paths.Media, p.Name))
	}
	if s, err := samba.LoadSettings(h.Paths.Settings); err == nil {
		for _, f := range s.Folders {
			places = append(places, filepath.Join(h.sharesDir(f.Pool), f.Dir))
		}
	}
	for _, dir := range places {
		root, err := os.OpenRoot(dir)
		if err != nil {
			continue
		}
		err = root.Rename(path.Join(samba.Trash, user), path.Join(samba.Trash, as))
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			h.log().Error("the trash of a deleted user", "in", dir, "err", err)
		}
		root.Close()
	}
}

// tidyTrash of one place. It is opened by itself: whoever may write there
// could make the trash a link, and nothing outside may be erased by that.
func (h *Helper) tidyTrash(ctx context.Context, dir string) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return
	}
	defer root.Close()
	h.emptyTrash(ctx, root, samba.Trash)
}

// emptyTrash erases files deleted more than a month ago, uploads that nobody
// finishes, and folders that became empty. vfs_recycle sets the time of access
// of what it deletes; for a file of somebody else it cannot, and the ctime
// tells when it was moved here (BUG-867).
func (h *Helper) emptyTrash(ctx context.Context, root *os.Root, dir string) {
	d, err := root.Open(dir)
	if err != nil {
		return
	}
	entries, _ := d.ReadDir(-1)
	d.Close()
	for _, e := range entries {
		at := path.Join(dir, e.Name())
		if ctx.Err() != nil {
			return
		}
		fi, err := root.Lstat(at)
		if err != nil {
			continue
		}
		if fi.IsDir() {
			h.emptyTrash(ctx, root, at)
			if strings.Count(at[strings.Index(at, samba.Trash):], "/") > 1 { // not the folder of a user itself
				_ = root.Remove(at) // refused while something is in it
			}
			continue
		}
		month := h.now().Add(-trashAge)
		if st, ok := fi.Sys().(*syscall.Stat_t); ok && time.Unix(st.Atim.Unix()).Before(month) && time.Unix(st.Ctim.Unix()).Before(month) || files.Leftover(fi, h.now()) {
			if err := root.Remove(at); err != nil {
				h.log().Warn("trash", "err", err)
			}
		}
	}
}
