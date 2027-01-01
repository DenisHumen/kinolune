// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Operations on a pool that has files (DIST-046).
const (
	// OpPoolPlan tells what a change gives (Goal, Disks to add, Devids to
	// take out) without changing anything; OpPoolChange starts it.
	OpPoolPlan   = "pool_plan"
	OpPoolChange = "pool_change"
	// OpPoolChangeCancel takes a running change back, OpPoolChangeRetry goes
	// on with one that has stopped.
	OpPoolChangeCancel = "pool_change_cancel"
	OpPoolChangeRetry  = "pool_change_retry"
	OpPoolTitle        = "pool_title"
	// OpPoolContents lists what would go with the pool.
	OpPoolContents = "pool_contents"
	// OpPoolDetach forgets the pool, OpPoolErase makes its disks empty.
	OpPoolDetach = "pool_detach"
	OpPoolErase  = "pool_erase"
	// OpPoolFound lists pools on the disks that are not connected,
	// OpPoolAttach connects one (UUID) under the name Pool.
	OpPoolFound  = "pool_found"
	OpPoolAttach = "pool_attach"
	// OpPoolKey gives an encrypted pool another recovery key (DIST-063).
	OpPoolKey = "pool_key"
)

var poolOps = []string{OpPoolPlan, OpPoolChange, OpPoolChangeCancel, OpPoolChangeRetry, OpPoolTitle, OpPoolContents,
	OpPoolDetach, OpPoolErase, OpPoolFound, OpPoolAttach, OpPoolKey}

// PoolContents is what is on a pool, for the question before it goes.
type PoolContents struct {
	// Away: the pool is not mounted, nobody can say what is on it.
	Away bool `json:"away,omitempty"`
	// Folders: the shared folders people made.
	Folders []string `json:"folders"`
	Media   Part     `json:"media"`
	Photos  Part     `json:"photos"`
	Shares  Part     `json:"shares"`
	Backups Part     `json:"backups"`
	// Versions: saved versions of files.
	Versions int `json:"versions"`
	// Copies: backups that include this pool.
	Copies []string `json:"copies"`
	// Apps that have their data or a folder here (DIST-050).
	Apps []string `json:"apps"`
}

// Part of a pool.
type Part struct {
	Files int64 `json:"files"`
	Bytes int64 `json:"bytes"`
	// More: counting took too long, there is more than that.
	More bool `json:"more,omitempty"`
	// Names of the first folders in it.
	Names []string `json:"names,omitempty"`
}

// countFor is how long the files of a pool are counted.
var countFor = 6 * time.Second

func (h *Helper) poolOp(ctx context.Context, req Request) (resp Response, err error) {
	c := &storage.Creator{Run: h.Run, Paths: h.Storage, Chown: h.lchown, Key: req.Key, Exposed: req.Exposed}
	if req.Op == OpPoolFound {
		resp.Found, err = storage.FindPools(ctx, h.Run, h.Storage)
		return resp, err
	}
	if err := storage.ValidName(req.Pool); err != nil {
		return resp, fail(CodeBadRequest, "%v", err)
	}
	i := slices.IndexFunc(storage.List(h.Storage), func(p storage.Pool) bool { return p.Name == req.Pool })
	switch {
	case req.Op == OpPoolAttach && (i >= 0 || h.isArchive(req.Pool)):
		return resp, fail(CodeConflict, "name_taken")
	case req.Op != OpPoolAttach && i < 0:
		return resp, fail(CodeNotFound, "no pool %q", req.Pool)
	}
	switch req.Op {
	case OpPoolContents:
		resp.Contents = h.poolContents(ctx, req.Pool)
		return resp, nil
	case OpPoolPlan:
		req.EraseCopies = true // asked before the change
		w, err := h.wish(ctx, req)
		if err != nil {
			return resp, err
		}
		plan, err := c.PlanChange(ctx, req.Pool, w)
		resp.ChangePlan = &plan
		return resp, err
	case OpPoolTitle:
		if err := storage.ValidTitle(req.Title); err != nil {
			return resp, fail(CodeBadRequest, "title")
		}
		return resp, h.storageLocked(func() error { return c.SetTitle(ctx, req.Pool, req.Title) })
	}
	if err := h.verifyAdmin(req); err != nil {
		return resp, err
	}
	h.log().Info(req.Op, "pool", req.Pool, "goal", req.Goal, "disks", req.Disks, "devids", req.Devids, "actor", req.Actor)
	err = h.storageLocked(func() error {
		switch req.Op {
		case OpPoolChange:
			w, err := h.wish(ctx, req)
			if err != nil {
				return err
			}
			plan, err := c.StartChange(ctx, req.Pool, w)
			resp.ChangePlan = &plan
			return err
		case OpPoolChangeCancel:
			return c.CancelChange(ctx, req.Pool)
		case OpPoolChangeRetry:
			return c.RetryChange(ctx, req.Pool)
		case OpPoolDetach, OpPoolErase:
			if slices.ContainsFunc(storage.List(h.Storage), func(p storage.Pool) bool { return p.Name == req.Pool && p.System }) {
				return &storage.RefusedError{Code: storage.RefuseSystem}
			}
			return h.takeOff(ctx, c, req.Pool, req.Op == OpPoolErase)
		case OpPoolKey:
			key, err := c.NewKey(ctx, req.Pool)
			resp.RecoveryKey = key
			if key != "" && err != nil { // it works, and so does the old one
				h.log().Error("the old key is not gone", "pool", req.Pool, "err", err)
				return nil
			}
			return err
		case OpPoolAttach:
			return h.bringIn(ctx, c, req.UUID, req.Pool)
		}
		return fail(CodeBadRequest, "unknown operation %q", req.Op)
	})
	if refused := (*storage.RefusedError)(nil); errors.As(err, &refused) {
		return resp, fail(CodeConflict, "%s", refused.Code)
	}
	if known := (*opError)(nil); err != nil && !errors.As(err, &known) {
		h.log().Error(req.Op, "pool", req.Pool, "err", err)
		return resp, fail(CodeFailed, "%v", err)
	}
	if err == nil {
		resp.Health = h.poolHealth(ctx)
	}
	return resp, err
}

func (h *Helper) lchown(path string, uid, gid int) error {
	if h.Chown != nil {
		return h.Chown(path, uid, gid)
	}
	return os.Lchown(path, uid, gid)
}

// wish reads the change from req; new disks are checked as root.
func (h *Helper) wish(ctx context.Context, req Request) (storage.Wish, error) {
	w := storage.Wish{Goal: req.Goal, Remove: req.Devids}
	if w.Goal != "" && !slices.Contains(storage.Goals, w.Goal) {
		return w, fail(CodeBadRequest, "unknown goal")
	}
	if len(req.Disks) == 0 {
		return w, nil
	}
	var err error
	w.Add, err = h.freeDisks(ctx, req)
	return w, err
}

// --- what is on a pool -------------------------------------------------------------------

func (h *Helper) poolContents(ctx context.Context, pool string) *PoolContents {
	out := &PoolContents{Folders: []string{}, Copies: []string{}, Apps: []string{}}
	if m, err := h.Apps(); err == nil {
		out.Apps = m.OnPool(pool)
	}
	if s, err := samba.LoadSettings(h.Paths.Settings); err == nil {
		for _, f := range s.Folders {
			if f.Uses(pool) {
				out.Folders = append(out.Folders, f.Name)
			}
		}
	}
	for _, t := range h.BackupManager(ctx).Targets() {
		if slices.ContainsFunc(t.Sources, func(s string) bool { return strings.HasPrefix(s, pool+"/") }) {
			out.Copies = append(out.Copies, t.Name)
		}
	}
	top := filepath.Join(h.Storage.Pools, pool)
	if _, _, mounted := h.usage(top); !mounted {
		out.Away = true
		return out
	}
	for _, sv := range h.SnapshotManager(ctx).List() {
		if sv.Pool == pool {
			out.Versions += len(sv.Snapshots)
		}
	}
	ctx, cancel := context.WithTimeout(ctx, countFor)
	defer cancel()
	for name, p := range map[string]*Part{"photos": &out.Photos, samba.FoldersDir: &out.Shares, "backups": &out.Backups, "media": &out.Media} {
		*p = count(ctx, filepath.Join(top, name))
	}
	return out
}

func count(ctx context.Context, dir string) Part {
	var p Part
	root, err := os.OpenRoot(dir)
	if err != nil {
		return p
	}
	defer root.Close()
	err = fs.WalkDir(root.FS(), ".", func(at string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil {
			return nil // what cannot be read cannot be counted
		}
		if d.IsDir() {
			if n := d.Name(); at != "." && strings.HasPrefix(n, ".") && !strings.Contains(at, "/") {
				return fs.SkipDir // the trash and the versions
			}
			if at != "." && !strings.Contains(at, "/") && len(p.Names) < 12 {
				p.Names = append(p.Names, d.Name())
			}
			return nil
		}
		if fi, err := d.Info(); err == nil && fi.Mode().IsRegular() {
			p.Files++
			p.Bytes += fi.Size()
		}
		return nil
	})
	p.More = err != nil
	return p
}

// --- taking a pool off ---------------------------------------------------------------------

// machineMark tells whether a pool comes back to the computer it left. It is a
// hash: the id itself is not for other computers.
func (h *Helper) machineMark() string {
	b, err := os.ReadFile("/etc/machine-id")
	if err != nil {
		return ""
	}
	sum := sha256.Sum256(append([]byte("kinolune-pool:"), b...))
	return hex.EncodeToString(sum[:8])
}

// mediaServices hold files of the pools open.
var mediaServices = []string{"smb.service", "alpha-media.service"}

// quiet runs f while nobody watches a film or writes over the network.
func (h *Helper) quiet(ctx context.Context, f func() error) error {
	var stopped []string
	defer func() {
		for _, s := range stopped {
			if _, err := h.Run.Run(context.WithoutCancel(ctx), "", "systemctl", "start", s); err != nil {
				h.log().Error("a service does not start again", "service", s, "err", err)
			}
		}
	}()
	for _, s := range mediaServices {
		if out, _ := h.Run.Run(ctx, "", "systemctl", "is-active", s); strings.TrimSpace(out) == "active" {
			stopped = append(stopped, s)
			if _, err := h.Run.Run(ctx, "", "systemctl", "stop", s); err != nil {
				return err
			}
		}
	}
	return f()
}

func (h *Helper) takeOff(ctx context.Context, c *storage.Creator, pool string, erase bool) (err error) {
	state := storage.Status(ctx, h.Run, h.Storage, pool, nil)
	if !erase {
		// Another computer could not tell what is missing and why.
		switch state.State {
		case storage.HealthOK:
		case storage.HealthChanging, storage.HealthRebuilding, storage.HealthChecking:
			return fail(CodeConflict, storage.RefuseBusy)
		default:
			return fail(CodeConflict, storage.RefuseDegraded)
		}
	}
	b := h.BackupManager(ctx)
	if slices.ContainsFunc(b.Restores(), func(r backup.Restore) bool {
		return r.Pool == pool && (r.State == "queued" || r.State == "running")
	}) {
		return fail(CodeConflict, "restoring")
	}
	// From here on: what is undone when the pool cannot go.
	var undo []func()
	defer func() {
		if err != nil {
			for _, f := range slices.Backward(undo) {
				f()
			}
		}
	}()
	undone := context.WithoutCancel(ctx)

	back, err := h.appsOffPool(ctx, pool)
	if err != nil {
		return err
	}
	undo = append(undo, back)
	copies, err := b.ForgetPool(ctx, pool)
	undo = append(undo, func() { b.RememberPool(pool, copies) })
	if errors.Is(err, backup.ErrBusy) {
		return fail(CodeConflict, "copying")
	}
	if err != nil {
		return err
	}
	var folders []samba.Folder
	if err := h.locked(func() error {
		old, err := samba.LoadSettings(h.Paths.Settings)
		if err != nil {
			return err
		}
		if err := h.libraryHolds(pool); err != nil {
			return err
		}
		s := old
		s.Folders = nil
		for _, f := range old.Folders {
			switch {
			case f.Busy() && f.Uses(pool):
				return fail(CodeConflict, "moving")
			case f.Pool == pool:
				folders = append(folders, f)
			default:
				s.Folders = append(s.Folders, f)
			}
		}
		if len(folders) == 0 {
			return nil
		}
		if err := h.applySharing(ctx, old, s); err != nil {
			return err
		}
		undo = append(undo, func() {
			_ = h.locked(func() error { return h.shareAgain(undone, folders) })
		})
		return nil
	}); err != nil {
		return err
	}
	if !erase {
		card := storage.Card{Name: pool, Machine: h.machineMark(), Copies: copies}
		for _, p := range storage.List(h.Storage) {
			if p.Name == pool {
				card.Title = p.Title
			}
		}
		if card.Folders, err = json.Marshal(folders); err != nil {
			return err
		}
		if err := storage.WriteCard(h.Storage, pool, card); err != nil {
			return err
		}
	}
	m := h.SnapshotManager(ctx)
	err = m.Locked(ctx, func() error {
		return h.quiet(ctx, func() error { return c.TakeOff(ctx, pool, erase) })
	})
	if errors.Is(err, storage.ErrInUse) || errors.Is(err, snapshots.ErrBusy) {
		return fail(CodeConflict, "in_use")
	}
	if err != nil {
		// The pool may be off already: the folders do not come back to nothing.
		if !slices.ContainsFunc(storage.List(h.Storage), func(p storage.Pool) bool { return p.Name == pool }) {
			undo = nil
		}
		return err
	}
	if erase {
		if err := m.Locked(ctx, func() error { return m.ForgetPool(pool) }); err != nil {
			h.log().Warn("settings of the versions stay", "pool", pool, "err", err)
		}
	}
	if m.Notices.Resolve != nil {
		for _, k := range []string{"raid:", "reserve:", "scrub:", "change:", "mass:"} {
			m.Notices.Resolve(k + pool)
		}
	}
	h.log().Info("pool is off", "pool", pool, "erased", erase)
	return nil
}

// shareAgain puts folders back into the settings. Under the users lock.
func (h *Helper) shareAgain(ctx context.Context, folders []samba.Folder) error {
	old, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		return err
	}
	s := old
	s.Folders = append(slices.Clone(old.Folders), folders...)
	return h.applySharing(ctx, old, s)
}

// --- bringing a pool in -----------------------------------------------------------------------

func (h *Helper) bringIn(ctx context.Context, c *storage.Creator, uuid, name string) error {
	_, card, err := c.BringIn(ctx, uuid, name)
	if err != nil {
		return err
	}
	m := h.SnapshotManager(ctx)
	if err := m.Locked(ctx, func() error { return m.Ensure(ctx, name) }); err != nil {
		h.log().Error("folders of snapshots", "pool", name, "err", err)
	}
	home := card.Machine != "" && card.Machine == h.machineMark()
	if home {
		h.BackupManager(ctx).RememberPool(name, renamed(card.Copies, name))
	}
	var folders []samba.Folder
	if len(card.Folders) > 0 && json.Unmarshal(card.Folders, &folders) != nil {
		h.log().Warn("the list of shared folders on the pool is damaged", "pool", name)
	}
	if err := h.locked(func() error { return h.foldersOfPool(ctx, name, folders, home) }); err != nil {
		// The files are there; the folders can be made anew over them.
		h.log().Error("shared folders of the pool", "pool", name, "err", err)
	}
	if m, err := h.Apps(); err == nil {
		was := ""
		if home {
			was = card.Name
		}
		m.PoolBack(ctx, name, was)
	}
	h.log().Info("pool connected", "pool", name, "folders", len(folders), "same_computer", home)
	return nil
}

func renamed(copies map[string][]string, pool string) map[string][]string {
	out := map[string][]string{}
	for id, src := range copies {
		for _, s := range src {
			if _, sub, ok := strings.Cut(s, "/"); ok && slices.Contains(storage.Subvolumes, sub) {
				out[id] = append(out[id], pool+"/"+sub)
			}
		}
	}
	return out
}

// foldersOfPool shares the folders that a pool brings. The list comes from the
// disk and is checked like one that a person sends. On another computer the
// names of people mean others: nobody gets in until an administrator says who.
func (h *Helper) foldersOfPool(ctx context.Context, pool string, folders []samba.Folder, home bool) error {
	s, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		return err
	}
	root, err := os.OpenRoot(h.sharesDir(pool))
	if err != nil {
		return err
	}
	defer root.Close()
	accts, members, err := h.humans()
	if err != nil {
		return err
	}
	var add []samba.Folder
	for _, f := range folders {
		if len(s.Folders)+len(add) >= maxFolders {
			break
		}
		if f.Dir == "" || path.Base(f.Dir) != f.Dir || strings.HasPrefix(f.Dir, ".") {
			continue
		}
		if fi, err := root.Lstat(f.Dir); err != nil || !fi.IsDir() {
			continue
		}
		f = f.Settled()
		f.Pool = pool
		people := map[string]string{}
		if home {
			for name, a := range f.People {
				if inAny(members, samba.NASGroups, name) && slices.ContainsFunc(accts, func(x account) bool { return x.name == name }) {
					people[name] = a
				}
			}
		} else {
			f.Everyone = samba.None
		}
		f.People = people
		all := samba.Settings{Folders: append(slices.Clone(s.Folders), add...)}
		if !samba.ValidFolderID(f.ID) || slices.ContainsFunc(all.Folders, func(x samba.Folder) bool { return x.ID == f.ID }) {
			var b [6]byte
			_, _ = rand.Read(b[:])
			f.ID = hex.EncodeToString(b[:])
		}
		name := f.Name
		for n := 2; n < 100; n++ {
			err = h.checkFolder(all, f)
			if known := (*opError)(nil); !errors.As(err, &known) || known.msg != "name_taken" {
				break
			}
			f.Name = fmt.Sprintf("%s %d", name, n)
		}
		if err != nil {
			h.log().Warn("a folder of the pool is not shared", "folder", name, "err", err)
			continue
		}
		if h.trashDir(root, f) != nil {
			f.Trash = false
		}
		add = append(add, f)
	}
	if len(add) == 0 {
		return nil
	}
	return h.shareAgain(ctx, add)
}

// ChangePool is the job of a change (storage.RunChange).
func (h *Helper) ChangePool(ctx context.Context, pool string) error {
	if err := storage.ValidName(pool); err != nil {
		return err
	}
	return (&storage.Creator{Run: h.Run, Paths: h.Storage}).RunChange(ctx, pool)
}
