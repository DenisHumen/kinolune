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
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// A library of the media server goes to another pool (DIST-048). The films
// stay where they are and can be watched while this helper copies them; then
// the daemon tells the media server the new folder, and only then the old
// files go, each after a look that the new one is the same. One at a time.
const (
	// OpLibraryMove tells how the move goes.
	OpLibraryMove = "library_move"
	// OpLibraryMoveStart begins one: Library.{Library, Title, By, From, Pool}.
	OpLibraryMoveStart = "library_move_start"
	// OpLibraryMoveSwitched: the media server uses the new folder now.
	OpLibraryMoveSwitched = "library_move_switched"
	// OpLibraryMoveStop gives up before that (Library.Error says why, "" when
	// a person wants it) or clears the result of one that is over.
	OpLibraryMoveStop = "library_move_stop"
)

// LibraryOps are done by the storage helper.
var LibraryOps = []string{OpLibraryMove, OpLibraryMoveStart, OpLibraryMoveSwitched, OpLibraryMoveStop, OpFilmsFolder}

// Phases of a move.
const (
	PhaseCopying  = "copying"
	PhaseCopied   = "copied" // the media server has to be told
	PhaseCleaning = "cleaning"
	PhaseDone     = "done"
	PhaseFailed   = "failed"
)

// LibraryMove is the move of one library. From and To are folders below the
// media folder ("tank/Films").
type LibraryMove struct {
	ID      string `json:"id"`
	Library int64  `json:"library"`
	Title   string `json:"title"`
	// By: the administrator who asked.
	By    string `json:"by,omitempty"`
	From  string `json:"from"`
	To    string `json:"to,omitempty"`
	Pool  string `json:"pool"`
	Phase string `json:"phase"`
	// Error: "no_room", "failed", "refused" (by the media server).
	Error string `json:"error,omitempty"`
	// Left: files that changed in the old folder meanwhile and stayed there.
	Left int `json:"left,omitempty"`
	// Moved: share of the copying done, 0–1.
	Moved float64 `json:"moved,omitempty"`
	// Checked: when the last look at the old folder before the switch began.
	Checked time.Time `json:"checked,omitzero"`
	// Copied: when the copy was whole. A file there that is older is still ours.
	Copied time.Time `json:"copied,omitzero"`
}

// Active: files are on their way.
func (m LibraryMove) Active() bool {
	return m.Phase == PhaseCopying || m.Phase == PhaseCopied || m.Phase == PhaseCleaning
}

func (m LibraryMove) unit() string { return "kinolune-library-" + m.ID + ".service" }

func (m LibraryMove) progressName() string { return "library-" + m.ID }

// top is the pool the library comes from, or a folder of the system disk.
func (m LibraryMove) top() string {
	top, _, _ := strings.Cut(m.From, "/")
	return top
}

// tmp is the copy until it is whole.
func (m LibraryMove) tmp() string { return path.Join(m.Pool, movingPrefix+m.ID) }

func (h *Helper) loadLibraryMove() (*LibraryMove, error) {
	b, err := os.ReadFile(h.Paths.LibraryMove)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var m LibraryMove
	if err := json.Unmarshal(b, &m); err != nil {
		return nil, err
	}
	return &m, nil
}

// libraryHolds refuses to let a pool go that a library is on its way from or to.
func (h *Helper) libraryHolds(pool string) error {
	m, err := h.loadLibraryMove()
	if err == nil && m != nil && m.Active() && (m.Pool == pool || m.top() == pool) {
		return fail(CodeConflict, "library_moving")
	}
	return err
}

func (h *Helper) saveLibraryMove(m LibraryMove) error {
	m.Moved = 0 // in the progress file
	b, err := json.Marshal(m)
	if err != nil {
		return err
	}
	return samba.WriteAtomic(h.Paths.LibraryMove, b, 0o644)
}

func (h *Helper) libraryOp(ctx context.Context, req Request) (Response, error) {
	if req.Op != OpLibraryMove && req.Library == nil {
		return Response{}, fail(CodeBadRequest, "library missing")
	}
	if req.Op == OpLibraryMoveStart {
		if err := h.poolReady(ctx, req.Library.Pool); err != nil {
			return Response{}, err
		}
	}
	var m *LibraryMove
	err := h.locked(func() (err error) {
		if m, err = h.loadLibraryMove(); err != nil {
			return err
		}
		switch req.Op {
		case OpLibraryMoveStart:
			if m != nil && m.Active() {
				return fail(CodeConflict, "moving")
			}
			m, err = h.startLibraryMove(ctx, *req.Library)
			return err
		case OpLibraryMoveSwitched, OpLibraryMoveStop:
			if m == nil || m.ID != req.Library.ID {
				return fail(CodeNotFound, "no such move")
			}
			if req.Op == OpLibraryMoveStop {
				m, err = h.stopLibraryMove(ctx, *m, req.Library.Error)
				return err
			}
			if m.Phase != PhaseCopied {
				return fail(CodeConflict, "%s", m.Phase)
			}
			m.Phase = PhaseCleaning
			if err := h.saveLibraryMove(*m); err != nil {
				return err
			}
			// The hourly run does it if this one does not start.
			if err := h.runLibraryMove(ctx, *m); err != nil {
				h.log().Warn("erasing the old folder in the background", "err", err)
			}
		}
		return nil
	})
	if err != nil {
		return Response{}, err
	}
	if m != nil && m.Phase == PhaseCopying {
		var st FolderState
		if b, err := os.ReadFile(h.progressFile(m.progressName())); err == nil {
			_ = json.Unmarshal(b, &st)
		}
		m.Moved = st.Moved
	}
	return Response{LibraryMove: m}, nil
}

func (h *Helper) startLibraryMove(ctx context.Context, want LibraryMove) (*LibraryMove, error) {
	from := path.Clean(want.From)
	if !fs.ValidPath(want.From) || from == "." || strings.HasPrefix(path.Base(from), ".") || want.Library <= 0 {
		return nil, fail(CodeBadRequest, "folder")
	}
	top, _, _ := strings.Cut(from, "/")
	if top == want.Pool {
		return nil, fail(CodeBadRequest, "the library is on this pool")
	}
	// SnapRAID would lose the protection of what is taken away.
	if h.isArchive(top) {
		return nil, fail(CodeConflict, "archive")
	}
	if _, _, mounted := h.usage(filepath.Join(h.Storage.Media, want.Pool)); !mounted {
		return nil, fail(CodeConflict, "pool_away")
	}
	root, err := os.OpenRoot(h.Storage.Media)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	if fi, err := root.Lstat(from); err != nil || !fi.IsDir() {
		return nil, fail(CodeNotFound, "no such folder")
	}
	var b [6]byte
	_, _ = rand.Read(b[:])
	m := LibraryMove{ID: hex.EncodeToString(b[:]), Library: want.Library, Title: want.Title, By: want.By,
		From: from, Pool: want.Pool, Phase: PhaseCopying}
	if err := h.saveLibraryMove(m); err != nil {
		return nil, err
	}
	if err := h.runLibraryMove(ctx, m); err != nil {
		_ = os.Remove(h.Paths.LibraryMove)
		return nil, err
	}
	h.log().Info("library is being moved", "library", m.Library, "from", m.From, "to", m.Pool)
	return &m, nil
}

func (h *Helper) runLibraryMove(ctx context.Context, m LibraryMove) error {
	return h.background(ctx, m.unit(), "Kinolune OS: moving a library", "move-library", m.ID)
}

func (h *Helper) stopLibraryMove(ctx context.Context, m LibraryMove, why string) (*LibraryMove, error) {
	switch m.Phase {
	case PhaseDone, PhaseFailed:
		return nil, os.Remove(h.Paths.LibraryMove)
	case PhaseCleaning:
		return nil, fail(CodeConflict, "%s", m.Phase) // the media server is there already
	}
	// Its job sees the same lock only at the end, so it cannot wait for us.
	_, _ = h.Run.Run(ctx, "", "systemctl", "stop", "--no-block", m.unit())
	if m.To != "" {
		// Whole, but nobody uses it: back under the name that is erased.
		root, err := os.OpenRoot(h.Storage.Media)
		if err != nil {
			return nil, err
		}
		defer root.Close()
		if err := root.Rename(m.To, m.tmp()); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
	}
	h.log().Info("library is not moved", "library", m.Library, "why", why)
	if why != "" {
		m.Phase, m.Error, m.To = PhaseFailed, why, ""
		if err := h.saveLibraryMove(m); err != nil {
			return nil, err
		}
		// The copying was done, and then the media server did not take it.
		if a, err := h.history().Begin(libraryTask(m)); err == nil {
			_ = a.End(tasks.Failed, why)
		}
	} else if err := os.Remove(h.Paths.LibraryMove); err != nil {
		return nil, err
	}
	if err := h.background(ctx, "kinolune-library-erase-"+m.ID+".service", "Kinolune OS: erasing a copy that is not needed", "tidy-folders"); err != nil {
		h.log().Warn("erasing in the background", "err", err)
	}
	if why == "" {
		return nil, nil
	}
	return &m, nil
}

// --- the job -----------------------------------------------------------------------------

// MoveLibrary does the work of the phase the move is in. Cut off anywhere it
// goes on from there: files that are copied are not copied again.
func (h *Helper) MoveLibrary(ctx context.Context, id string) error {
	m, err := h.loadLibraryMove()
	if err != nil || m == nil || m.ID != id || (m.Phase != PhaseCopying && m.Phase != PhaseCleaning) {
		return err
	}
	defer os.Remove(h.progressFile(m.progressName()))
	top := m.top()
	_, err = os.Lstat(filepath.Join(h.Storage.Pools, top))
	onPool := err == nil
	// After a start of the machine the pools may come a little later.
	for end := h.now().Add(5 * time.Minute); ; {
		a := !onPool
		if onPool {
			_, _, a = h.usage(filepath.Join(h.Storage.Media, top))
		}
		if _, _, b := h.usage(filepath.Join(h.Storage.Media, m.Pool)); a && b {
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
	root, err := os.OpenRoot(h.Storage.Media)
	if err != nil {
		return err
	}
	defer root.Close()
	work := h.copyLibrary
	if m.Phase == PhaseCleaning {
		work = h.cleanLibrary
	}
	phase := m.Phase
	err = work(ctx, root, m)
	if ctx.Err() != nil {
		return ctx.Err() // stopped, or the machine goes down
	}
	if err != nil {
		h.log().Error("library move", "phase", phase, "err", err)
		if phase == PhaseCleaning {
			return err // the library is in its new place; the hourly run tries again
		}
		m.Phase, m.Error, m.To = PhaseFailed, "failed", ""
		if errors.Is(err, errNoRoom) || errors.Is(err, syscall.ENOSPC) {
			m.Error = "no_room"
		}
	}
	e := h.locked(func() error {
		now, err := h.loadLibraryMove()
		if err != nil || now == nil || now.ID != id || now.Phase != phase {
			return err // given up meanwhile
		}
		return h.saveLibraryMove(*m)
	})
	if m.Phase == PhaseFailed {
		h.TidyFolders(ctx)
	}
	return errors.Join(err, e)
}

// copyLibrary goes over the folder until a round finds nothing new.
func (h *Helper) copyLibrary(ctx context.Context, root *os.Root, m *LibraryMove) error {
	if m.To != "" {
		if _, err := root.Lstat(m.tmp()); errors.Is(err, fs.ErrNotExist) {
			if _, err := root.Lstat(m.To); err == nil {
				m.Phase = PhaseCopied // cut off right after the rename
				return nil
			}
		}
	}
	var need int64
	if err := eachFile(ctx, root, m.From, m.tmp(), m.Checked, func(_, _ string, fi fs.FileInfo, same, _ bool) error {
		if !same && fi.Mode().IsRegular() {
			need += fi.Size()
		}
		return nil
	}); err != nil {
		return err
	}
	if _, free, _ := h.usage(filepath.Join(h.Storage.Media, m.Pool)); free < uint64(need)+moveSpare {
		return errNoRoom
	}
	var done int64
	var said time.Time
	c := &snapshots.Copier{From: root, To: root, Progress: func(n int64) {
		done += n
		if now := time.Now(); now.Sub(said) > time.Second {
			said = now
			b, _ := json.Marshal(FolderState{Moved: min(float64(done)/float64(max(need, 1)), 0.99)})
			_ = samba.WriteAtomic(h.progressFile(m.progressName()), b, 0o644)
		}
	}}
	for round := 0; ; round++ {
		m.Checked = time.Now()
		n, err := mirror(ctx, c, m.From, m.tmp(), time.Time{}, notFilms)
		if err != nil {
			return err
		}
		if n == 0 {
			break
		}
		if round == 9 {
			// Somebody writes all the time: what comes later is looked at again
			// after the switch.
			break
		}
	}
	if _, err := h.Run.Run(ctx, "", "btrfs", "filesystem", "sync", filepath.Join(h.Storage.Pools, m.Pool)); err != nil {
		return err
	}
	for n := 1; ; n++ {
		to := path.Join(m.Pool, path.Base(m.From))
		if n > 1 {
			to = fmt.Sprintf("%s-%d", to, n)
		}
		if _, err := root.Lstat(to); errors.Is(err, fs.ErrNotExist) {
			m.To = to
			break
		} else if err != nil {
			return err
		}
	}
	return h.locked(func() error {
		if now, err := h.loadLibraryMove(); err != nil || now == nil || now.ID != m.ID || now.Phase != PhaseCopying {
			return errors.Join(err, errors.New("given up meanwhile"))
		}
		m.Copied = time.Now()
		// Known before it happens: a cut right after the rename finds it.
		if err := h.saveLibraryMove(*m); err != nil {
			return err
		}
		if err := root.Rename(m.tmp(), m.To); err != nil {
			return err
		}
		// The name too: the old files must not go before it is on the disk (BUG-926).
		if _, err := h.Run.Run(ctx, "", "btrfs", "filesystem", "sync", filepath.Join(h.Storage.Pools, m.Pool)); err != nil {
			return errors.Join(err, root.Rename(m.To, m.tmp()))
		}
		m.Phase = PhaseCopied
		return nil
	})
}

// cleanLibrary erases the old files. What changed there after the last round
// goes to the new place, unless another file is there by now: then it stays.
func (h *Helper) cleanLibrary(ctx context.Context, root *os.Root, m *LibraryMove) error {
	if _, err := root.Lstat(m.From); errors.Is(err, fs.ErrNotExist) {
		m.Phase = PhaseDone
		return nil
	}
	// Without the new place nothing may go. Held open, its pool cannot be
	// taken away while the old files are erased.
	held, err := root.Open(m.To)
	if err != nil {
		return err
	}
	defer held.Close()
	// Containers that were given the library go with it (BUG-928).
	from := h.libraryPlace(m.From)
	back, err := h.appsOffFolder(ctx, from, appPatience)
	if err != nil {
		return err
	}
	defer back()
	if a, err := h.Apps(); err == nil {
		a.FolderMoved(ctx, from, h.libraryPlace(m.To))
	}
	c := &snapshots.Copier{From: root, To: root}
	m.Left = 0
	// What goes here has to be on the disk there first (BUG-926).
	flush := func() error {
		_, err := h.Run.Run(ctx, "", "btrfs", "filesystem", "sync", filepath.Join(h.Storage.Pools, m.Pool))
		return err
	}
	if err := flush(); err != nil {
		return err
	}
	writing := 0
	var took [][2]string // from, to
	if err := eachFile(ctx, root, m.From, m.To, m.Checked, func(src, dst string, fi fs.FileInfo, same, late bool) error {
		if same || !late {
			if same && beingWritten(root, src) {
				writing++ // it pauses, and goes on in a moment
				return nil
			}
			// The same, or the new place has gone on: changed or deleted there.
			return root.Remove(src)
		}
		if there, err := root.Lstat(dst); err == nil && !m.ours(there) {
			m.Left++
			return nil
		} else if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		if beingWritten(root, src) {
			writing++ // half of a file is none
			return nil
		}
		if err := makeDirs(c, path.Dir(src), path.Dir(dst), m.From); err != nil {
			return err
		}
		// Beside the library until it is whole.
		if err := root.RemoveAll(m.tmp()); err != nil {
			return err
		}
		if err := c.Copy(ctx, src, m.tmp()); err != nil {
			return err
		}
		if err := root.Rename(m.tmp(), dst); err != nil {
			return err
		}
		took = append(took, [2]string{src, dst})
		return nil
	}); err != nil {
		return err
	}
	if len(took) > 0 {
		if err := flush(); err != nil {
			return err
		}
	}
	for _, t := range took {
		fi, err := root.Lstat(t[0])
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		if whole, err := sameFile(root, root, t[0], t[1], fi); err != nil {
			return err
		} else if !whole || beingWritten(root, t[0]) {
			writing++ // half of a file is none
			if err := root.Remove(t[1]); err != nil && !errors.Is(err, fs.ErrNotExist) {
				return err
			}
		} else if err := root.Remove(t[0]); err != nil {
			return err
		}
	}
	if err := removeEmpty(ctx, root, m.From); err != nil {
		return err
	}
	if writing > 0 {
		return fmt.Errorf("%d files of the old folder are being written, the next run takes them", writing)
	}
	m.Phase = PhaseDone
	h.log().Info("library moved", "library", m.Library, "to", m.To, "left", m.Left)
	return nil
}

// libraryPlace is the path containers are given for a folder of the library:
// the films of a pool are mounted in the media folder from the pool itself.
func (h *Helper) libraryPlace(p string) string {
	top, rest, _ := strings.Cut(p, "/")
	if slices.ContainsFunc(storage.List(h.Storage), func(x storage.Pool) bool { return x.Name == top }) {
		return filepath.Join(h.Storage.Pools, top, "media", rest)
	}
	return filepath.Join(h.Storage.Media, p)
}

// ours: a file of the new place as the copying left it. Nobody works there
// before the switch.
func (m LibraryMove) ours(fi fs.FileInfo) bool {
	st, ok := fi.Sys().(*syscall.Stat_t)
	return ok && time.Unix(st.Ctim.Unix()).Before(m.Copied)
}

func changedSince(fi fs.FileInfo, t time.Time) bool {
	st, ok := fi.Sys().(*syscall.Stat_t)
	// A little earlier: the clock of the files ticks slower.
	return !ok || !time.Unix(st.Ctim.Unix()).Before(t.Add(-time.Second))
}

// beingWritten: a program has the file open for writing. The kernel gives no
// read lease on such a file; where a file system knows no leases, nobody is seen.
func beingWritten(root *os.Root, name string) bool {
	f, err := root.OpenFile(name, os.O_RDONLY|unix.O_NONBLOCK|unix.O_NOFOLLOW, 0)
	if err != nil {
		return false
	}
	defer f.Close()
	_, err = unix.FcntlInt(f.Fd(), unix.F_SETLEASE, unix.F_RDLCK)
	if err == nil {
		_, _ = unix.FcntlInt(f.Fd(), unix.F_SETLEASE, unix.F_UNLCK)
	}
	return errors.Is(err, unix.EAGAIN)
}

// notFilms: belongs to the disk, not to the library: the trash of SRV-030 and
// the previous versions, which are mounted in the media folder of a pool.
func notFilms(name string) bool {
	return name == ".kinolune-trash" || name == ".kinolune-uploads" || name == ".snapshots"
}

func sameFile(from, to *os.Root, src, dst string, a fs.FileInfo) (bool, error) {
	b, err := to.Lstat(dst)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil || a.Mode().Type() != b.Mode().Type() {
		return false, err
	}
	if a.Mode()&fs.ModeSymlink != 0 {
		x, err := from.Readlink(src)
		if err != nil {
			return false, err
		}
		y, err := to.Readlink(dst)
		return x == y, err
	}
	return a.Size() == b.Size() && a.ModTime().Equal(b.ModTime()), nil
}

// eachFile calls f for every file and link below src. Sockets and devices
// are nothing of a library. late: the file changed after since, or a folder it
// is in did: a folder that was renamed to this place brings files with old
// times (BUG-921).
func eachFile(ctx context.Context, root *os.Root, src, dst string, since time.Time, f func(src, dst string, fi fs.FileInfo, same, late bool) error) error {
	return eachIn(ctx, root, src, dst, since, false, f)
}

func eachIn(ctx context.Context, root *os.Root, src, dst string, since time.Time, moved bool, f func(src, dst string, fi fs.FileInfo, same, late bool) error) error {
	names, err := namesIn(root, src)
	if err != nil {
		return err
	}
	for _, n := range names {
		if err := ctx.Err(); err != nil {
			return err
		}
		s, d := path.Join(src, n), path.Join(dst, n)
		fi, err := root.Lstat(s)
		if errors.Is(err, fs.ErrNotExist) || notFilms(n) {
			continue
		}
		if err != nil {
			return err
		}
		switch {
		case fi.IsDir():
			if err := eachIn(ctx, root, s, d, since, moved || changedSince(fi, since), f); err != nil && !errors.Is(err, fs.ErrNotExist) {
				return err
			}
		case fi.Mode().IsRegular(), fi.Mode()&fs.ModeSymlink != 0:
			same, err := sameFile(root, root, s, d, fi)
			if err != nil {
				return err
			}
			if err := f(s, d, fi, same, moved || changedSince(fi, since)); err != nil && !errors.Is(err, fs.ErrNotExist) {
				return err
			}
		}
	}
	return nil
}

func namesIn(root *os.Root, dir string) ([]string, error) {
	d, err := root.Open(dir)
	if err != nil {
		return nil, err
	}
	defer d.Close()
	return d.Readdirnames(-1)
}

// mirror makes dst what src is now and returns how many things it had to
// change.
//
// A file is copied again when its size or time differ, or when anything about
// it (rights, attributes) changed after since. skip: names that stay behind.
func mirror(ctx context.Context, c *snapshots.Copier, src, dst string, since time.Time, skip func(string) bool) (int, error) {
	if err := c.To.Mkdir(dst, 0o700); err != nil && !errors.Is(err, fs.ErrExist) {
		return 0, err
	}
	names, err := namesIn(c.From, src)
	if err != nil {
		return 0, err
	}
	changed := 0
	there, err := namesIn(c.To, dst)
	if err != nil {
		return 0, err
	}
	now := make(map[string]bool, len(names))
	for _, n := range names {
		now[n] = true
	}
	for _, n := range there {
		if !now[n] { // deleted or renamed meanwhile
			if err := c.To.RemoveAll(path.Join(dst, n)); err != nil {
				return 0, err
			}
			changed++
		}
	}
	for _, n := range names {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		s, d := path.Join(src, n), path.Join(dst, n)
		fi, err := c.From.Lstat(s)
		if errors.Is(err, fs.ErrNotExist) || skip(n) {
			continue
		}
		if err != nil {
			return 0, err
		}
		if old, err := c.To.Lstat(d); err == nil && old.IsDir() != fi.IsDir() {
			if err := c.To.RemoveAll(d); err != nil {
				return 0, err
			}
		}
		if fi.IsDir() {
			k, err := mirror(ctx, c, s, d, since, skip)
			if errors.Is(err, fs.ErrNotExist) {
				k, err = 1, nil // gone meanwhile: the next round
			}
			if err != nil {
				return 0, err
			}
			changed += k
			continue
		}
		same, err := sameFile(c.From, c.To, s, d, fi)
		if err != nil {
			return 0, err
		}
		same = same && (since.IsZero() || !changedSince(fi, since))
		if same || !fi.Mode().IsRegular() && fi.Mode()&fs.ModeSymlink == 0 {
			continue
		}
		if err := c.To.RemoveAll(d); err != nil {
			return 0, err
		}
		if err := c.Copy(ctx, s, d); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return 0, err
		}
		changed++
	}
	return changed, c.Dress(src, dst)
}

// makeDirs makes the folders above a file that came late; stop is the folder
// of the library.
func makeDirs(c *snapshots.Copier, src, dst, stop string) error {
	if _, err := c.To.Lstat(dst); err == nil || src == stop {
		return err
	}
	if err := makeDirs(c, path.Dir(src), path.Dir(dst), stop); err != nil {
		return err
	}
	if err := c.To.Mkdir(dst, 0o700); err != nil {
		return err
	}
	return c.Dress(src, dst)
}

// removeEmpty removes the folders that hold nothing any more; the folder of a
// whole pool is a mount and stays.
func removeEmpty(ctx context.Context, root *os.Root, dir string) error {
	names, err := namesIn(root, dir)
	if err != nil {
		return err
	}
	for _, n := range names {
		if err := ctx.Err(); err != nil {
			return err
		}
		if fi, err := root.Lstat(path.Join(dir, n)); err == nil && fi.IsDir() && !notFilms(n) {
			if err := removeEmpty(ctx, root, path.Join(dir, n)); err != nil {
				return err
			}
		}
	}
	err = root.Remove(dir)
	if errors.Is(err, syscall.ENOTEMPTY) || errors.Is(err, syscall.EBUSY) || errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	return err
}

// tidyLibraryMove goes on with a move that a restart has cut off and erases
// copies nobody needs.
func (h *Helper) tidyLibraryMove(ctx context.Context, pools []string) {
	root, err := os.OpenRoot(h.Storage.Media)
	if err != nil {
		return
	}
	defer root.Close()
	for _, p := range pools {
		names, _ := namesIn(root, p)
		// Read after the names: a copy that has just begun is known then.
		m, err := h.loadLibraryMove()
		if err != nil {
			h.log().Error("library move", "err", err)
			return
		}
		for _, n := range names {
			if strings.HasPrefix(n, movingPrefix) && (m == nil || !m.Active() || n != movingPrefix+m.ID) {
				if err := root.RemoveAll(path.Join(p, n)); err != nil {
					h.log().Error("erasing", "pool", p, "err", err)
				}
			}
		}
	}
	m, err := h.loadLibraryMove()
	if err != nil || m == nil || (m.Phase != PhaseCopying && m.Phase != PhaseCleaning) {
		return
	}
	if out, _ := h.Run.Run(ctx, "", "systemctl", "show", "--property=ActiveState", "--value", m.unit()); strings.TrimSpace(out) == "inactive" {
		if err := h.runLibraryMove(ctx, *m); err != nil {
			h.log().Error("a library move does not go on", "err", err)
		}
	}
}
