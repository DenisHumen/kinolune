// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
)

// failure of a job with its reason for the page.
type failure struct {
	why string
	err error
}

func (f *failure) Error() string { return f.why + ": " + f.err.Error() }
func (f *failure) Unwrap() error { return f.err }

func why(code string, err error) error {
	if err == nil {
		return nil
	}
	if f := new(failure); errors.As(err, &f) && f.why == ErrSystemFull {
		code = ErrSystemFull
	} else if full(err) && code != ErrSystemFull {
		code = ErrNoRoom
	}
	return &failure{code, err}
}

func full(err error) bool {
	return errors.Is(err, syscall.ENOSPC) || err != nil && strings.Contains(err.Error(), "no space left on device")
}

// onSystem is why for work that writes only to the system disk.
func onSystem(code string, err error) error {
	if full(err) {
		code = ErrSystemFull
	}
	return why(code, err)
}

// errTaken: a person has stopped the job, or begun another.
var errTaken = errors.New("the app has another job now")

// Steps of a job. While it fetches nothing has changed yet, and a person may
// stop it.
const (
	stepFetch  = "fetch"
	stepStart  = "start"
	stepSwitch = "switch" // the new version has the data
)

const (
	maxTries = 10            // beginnings of one job
	pullFor  = 6 * time.Hour // one image
)

// step changes the record while this job still has it.
func (m *Manager) step(a *App, f func(x *App)) error {
	x, err := m.change(a.ID, func(x *App) error {
		if x.Phase != a.Phase || !x.Since.Equal(a.Since) {
			return errTaken
		}
		f(x)
		return nil
	})
	if err == nil {
		*a = x
	}
	return err
}

// over: the record when a job has ended. A change whose images did not come
// has not happened.
func over(x *App, code, detail string) {
	if x.Was != nil {
		was := *x.Was
		was.State = x.State
		*x = was
	}
	if len(detail) > 2*detailSize {
		detail = strings.ToValidUTF8(detail[:2*detailSize], "")
	}
	x.Phase, x.Step, x.MoveTo, x.Because, x.Error, x.Detail = "", "", "", "", code, detail
	x.Done, x.Of, x.Tries, x.Since, x.Fetching, x.Was, x.Erase = 0, 0, 0, time.Time{}, nil, nil, false
}

// Job does what the record of the app asks for. It is cut off by a power
// cut or a stop at any line, and begins again.
func (m *Manager) Job(ctx context.Context, id string) error {
	a, err := m.Load(id)
	if err != nil {
		return err
	}
	if a.Phase == "" {
		return nil
	}
	if err := m.step(&a, func(x *App) { x.Tries++ }); err != nil {
		return err
	}
	if a.Tries > maxTries {
		return m.finish(ctx, a, errors.New("the work was cut off again and again"))
	}
	if a.Phase != PhaseRemoving || a.Erase {
		if err := m.waitPool(ctx, a.Pool); err != nil {
			return m.finish(ctx, a, why(ErrPoolAway, err))
		}
	}
	switch a.Phase {
	case PhaseInstalling:
		err = m.install(ctx, &a)
	case PhaseUpdating:
		err = m.update(ctx, &a)
	case PhaseUndoing:
		if err = m.undo(ctx, &a); err == nil {
			err = m.install(ctx, &a)
		}
	case PhaseMoving:
		err = m.move(ctx, &a)
	case PhaseRemoving:
		if err = m.remove(ctx, a); err == nil {
			return nil
		}
	default:
		err = fmt.Errorf("unknown phase %q", a.Phase)
	}
	return m.finish(ctx, a, err)
}

func (m *Manager) finish(ctx context.Context, a App, err error) error {
	if ctx.Err() != nil {
		return ctx.Err() // it goes on after the start
	}
	if errors.Is(err, errTaken) {
		return nil
	}
	code, detail := "", ""
	if err != nil {
		code, detail = ErrFailed, err.Error()
		var f *failure
		if errors.As(err, &f) {
			code, detail = f.why, f.err.Error()
		}
		m.log().Error("app", "id", a.ID, "phase", a.Phase, "why", code, "err", err)
	}
	var fetched []string
	e := m.step(&a, func(x *App) {
		fetched = x.Fetching
		over(x, code, detail)
	})
	m.dropImages(ctx, fetched)
	m.tidyPool(ctx, a.Pool)
	return errors.Join(err, e)
}

func (m *Manager) waitPool(ctx context.Context, pool string) error {
	for end := time.Now().Add(5 * time.Minute); !m.there(pool); {
		if m.Settle < time.Second || time.Now().After(end) {
			return fmt.Errorf("the pool %s is not mounted", pool)
		}
		if err := pause(ctx, 5*time.Second); err != nil {
			return err
		}
	}
	return nil
}

func pause(ctx context.Context, d time.Duration) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(d):
		return nil
	}
}

// --- images -------------------------------------------------------------------------------

func (m *Manager) imageRoom() uint64 {
	if m.ImageRoom != nil {
		return m.ImageRoom()
	}
	var st syscall.Statfs_t
	if syscall.Statfs("/var/lib/containers", &st) != nil && syscall.Statfs("/var/lib", &st) != nil {
		return 0
	}
	return st.Bavail * uint64(st.Bsize)
}

// digest of an image. After a power cut the router comes up later than we
// do.
func (m *Manager) digest(ctx context.Context, image string) (string, error) {
	end := time.Now().Add(m.Patience)
	for {
		d, err := m.Registry.Digest(ctx, image)
		if err == nil || errors.Is(err, ErrNoImage) || !time.Now().Before(end) {
			return d, err
		}
		if err := pause(ctx, 10*time.Second); err != nil {
			return "", err
		}
	}
}

// fetch the images without a digest (or all, with fresh) and write the
// digests into services. It changes nothing that runs.
func (m *Manager) fetch(ctx context.Context, a *App, services []Service, fresh bool) (changed bool, err error) {
	for i := range services {
		s := &services[i]
		if err := m.step(a, func(x *App) {
			if x.Step == "" {
				x.Step = stepFetch
			}
			x.Done, x.Of = i, len(services)
		}); err != nil {
			return false, err
		}
		digest := s.Digest
		if digest == "" || fresh {
			if digest, err = m.digest(ctx, s.Image); err != nil {
				return false, why(ErrImage, err)
			}
		}
		at := repository(s.Image) + "@" + digest
		// First the record, then the image: another app that goes away now
		// leaves it here.
		if err := m.step(a, func(x *App) {
			if !slices.Contains(x.Fetching, at) {
				x.Fetching = append(x.Fetching, at)
			}
		}); err != nil {
			return false, err
		}
		if _, err := m.Run.Run(ctx, "", "podman", "image", "exists", at); err != nil {
			if free := m.imageRoom(); free < imageSpare {
				return false, why(ErrSystemFull, fmt.Errorf("%d bytes free on the system disk", free))
			}
			pull, done := context.WithTimeout(ctx, pullFor)
			_, err := m.Run.Run(pull, "", "podman", "pull", "--quiet", "--retry=5", "--signature-policy="+m.Policy, at)
			done()
			if err != nil {
				return false, onSystem(ErrImage, err)
			}
		}
		if digest != s.Digest {
			s.Digest, changed = digest, true
		}
	}
	return changed, nil
}

// repository of an image: its name without a tag.
func repository(image string) string {
	full, _, _ := strings.Cut(FullImage(image), "@")
	if i := strings.LastIndex(full, ":"); i > strings.LastIndex(full, "/") {
		full = full[:i]
	}
	return full
}

// images of an app as Podman names them; before: those of the last version.
func images(a App, before bool) []string {
	var out []string
	for _, s := range a.Services {
		d := s.Digest
		if before {
			d = a.Before[s.Name]
		}
		if d != "" {
			out = append(out, repository(s.Image)+"@"+d)
		}
	}
	return out
}

// dropImages that no app runs, fetches or may go back to. Only images we
// fetched: a person may keep others with Podman by hand.
func (m *Manager) dropImages(ctx context.Context, list []string) {
	if len(list) == 0 {
		return
	}
	// Under the lock: a job that is about to use one writes that first.
	_ = m.locked(func() error {
		used := map[string]bool{}
		note := func(refs []string) {
			for _, r := range refs {
				_, d, _ := strings.Cut(r, "@")
				used[d] = true
			}
		}
		for _, x := range m.All() {
			note(images(x, false))
			note(images(x, true))
			note(x.Fetching)
			if x.Was != nil {
				note(images(*x.Was, false))
			}
		}
		for _, r := range list {
			if _, d, _ := strings.Cut(r, "@"); used[d] {
				continue
			}
			if _, err := m.Run.Run(ctx, "", "podman", "image", "rm", "--ignore", r); err != nil {
				m.log().Warn("an old image stays", "image", r, "err", err)
			}
		}
		return nil
	})
}

// ranges of user numbers for containers. The files are of the computer, not of
// the image: a system that was installed before has them without our line.
// The range is after FileOwner, before the numbers systemd keeps (0x7FFE0000)
// and under 2^31: some programs take more for negative. Room for 2046
// containers.
func (m *Manager) ranges() error {
	for _, p := range m.Ranges {
		b, err := os.ReadFile(p)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		if slices.ContainsFunc(strings.Split(string(b), "\n"), func(l string) bool { return strings.HasPrefix(l, "containers:") }) {
			continue
		}
		if len(b) > 0 && b[len(b)-1] != '\n' {
			b = append(b, '\n')
		}
		if err := samba.WriteAtomic(p, append(b, "containers:1879179264:268173312\n"...), 0o644); err != nil {
			return err
		}
	}
	return nil
}

// --- the jobs -----------------------------------------------------------------------------

// install is also the end of the other jobs: what is left to do is the same.
func (m *Manager) install(ctx context.Context, a *App) error {
	if err := m.ranges(); err != nil {
		return err
	}
	if a.MoveFrom != "" && !realDir(m.Render.Dir(a.Pool, a.ID)) {
		return m.moveBack(ctx, a, errors.New("the move was cut off"))
	}
	services := slices.Clone(a.Services)
	if _, err := m.fetch(ctx, a, services, false); err != nil {
		return err
	}
	var gone []string
	if err := m.step(a, func(x *App) {
		x.Services, x.Fetching, x.Step = services, nil, stepStart
		if x.Was == nil {
			return
		}
		now := images(*x, false)
		if !slices.Equal(now, images(*x.Was, false)) { // the way back is to this record no longer
			gone = append(images(*x.Was, false), images(*x.Was, true)...)
			x.Before, x.BeforeAt = nil, time.Time{}
		}
		x.Was = nil
	}); err != nil {
		return err
	}
	if err := m.data(ctx, *a); err != nil {
		return why(ErrFailed, err)
	}
	// This also writes the record once more, now there is a place beside the
	// data.
	if err := m.step(a, func(x *App) { x.HasData = true }); err != nil {
		return err
	}
	_ = m.down(ctx, *a, true)
	err := why(ErrStart, m.startAgain(ctx, *a))
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if a.MoveFrom != "" {
		if err != nil {
			return m.moveBack(ctx, a, err)
		}
		before := images(*a, true)
		m.dropOld(ctx, *a)
		// The snapshot of the last update is gone: no way back after a move.
		if err := m.step(a, func(x *App) { x.MoveFrom, x.Before, x.BeforeAt = "", nil, time.Time{} }); err != nil {
			return err
		}
		gone = append(gone, before...)
	}
	m.dropImages(ctx, gone)
	if a.Because != "" {
		if err != nil {
			return why(ErrStart, errors.Join(errors.New(a.Because), err))
		}
		return why(ErrUndone, errors.New(a.Because))
	}
	return err
}

// startAgain writes the units; unless a person has stopped the app it starts
// and has to keep running.
func (m *Manager) startAgain(ctx context.Context, a App) error {
	if err := m.write(ctx, a); err != nil {
		return onSystem(ErrStart, err)
	}
	if a.Stopped {
		return m.enable(ctx, a)
	}
	if err := m.up(ctx, a); err != nil {
		return err
	}
	return m.ready(ctx, a)
}

// realDir: a folder and not a link to one.
func realDir(p string) bool {
	fi, err := os.Lstat(p)
	return err == nil && fi.IsDir()
}

// appsDir of a pool. The disk may come from anywhere: a link in its place
// would have us work as root wherever it leads.
func (m *Manager) appsDir(ctx context.Context, pool string, create bool) (string, error) {
	at := filepath.Join(m.Render.Pools, pool, "apps")
	if _, err := os.Lstat(at); create && errors.Is(err, fs.ErrNotExist) { // a pool of an earlier version
		if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "create", at); err != nil {
			return "", err
		}
	}
	f, err := openFolder(at)
	if err != nil {
		return "", err
	}
	defer f.Close()
	if create {
		self := fmt.Sprintf("/proc/self/fd/%d", f.Fd())
		if err := errors.Join(os.Chown(self, os.Geteuid(), os.Getegid()), os.Chmod(self, 0o700)); err != nil {
			return "", err
		}
	}
	return at, nil
}

// label the files for containers: SELinux keeps them from all others.
func (m *Manager) label(ctx context.Context, at string) error {
	if _, err := os.Lstat("/sys/fs/selinux/enforce"); err != nil {
		return nil
	}
	_, err := m.Run.Run(ctx, "", "chcon", "-R", "system_u:object_r:container_file_t:s0", at)
	return err
}

// data makes the folders of the app. A new one begins with what the image
// has there, as a volume of Docker does.
func (m *Manager) data(ctx context.Context, a App) error {
	if _, err := m.appsDir(ctx, a.Pool, true); err != nil {
		return err
	}
	dir := m.Render.Dir(a.Pool, a.ID)
	switch fi, err := os.Lstat(dir); {
	case errors.Is(err, fs.ErrNotExist) && a.HasData:
		return fmt.Errorf("the data of %s is not on the pool %s", a.ID, a.Pool)
	case errors.Is(err, fs.ErrNotExist):
		if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "create", dir); err != nil {
			return err
		}
	case err != nil:
		return err
	case !fi.IsDir():
		return fmt.Errorf("%s is not a folder", dir)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	for _, name := range a.DataDirs() {
		if fi, err := root.Lstat(name); err == nil {
			if !fi.IsDir() {
				return fmt.Errorf("%s of %s is not a folder", name, a.ID)
			}
			if at := filepath.Join(dir, name); !labelled(at) {
				if err := m.label(ctx, at); err != nil {
					return err
				}
			}
			continue
		}
		tmp := movingPrefix + name
		if err := root.RemoveAll(tmp); err != nil {
			return err
		}
		if err := m.seed(ctx, a, name, root, tmp); err != nil {
			return err
		}
		if err := m.label(ctx, filepath.Join(dir, tmp)); err != nil {
			return err
		}
		if err := root.Rename(tmp, name); err != nil {
			return err
		}
	}
	return nil
}

func (m *Manager) owner(uid, gid int) (int, int) {
	if m.Owner != nil {
		return m.Owner(uid, gid)
	}
	if gid != m.Render.PeopleID {
		gid = FileOwner + gid%ids
	}
	return FileOwner + uid%ids, gid
}

// seed makes a new folder. It belongs to whom the image gives it, or to the user
// the file names: with root's folder that one could not write a thing.
func (m *Manager) seed(ctx context.Context, a App, name string, root *os.Root, tmp string) error {
	if err := m.fill(ctx, a, name, root, tmp); err != nil {
		return err
	}
	uid, gid, named := a.writer(name)
	if !named {
		return nil
	}
	uid, gid = m.owner(uid, gid)
	return fs.WalkDir(root.FS(), tmp, func(p string, _ fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		return root.Lchown(p, uid, gid)
	})
}

// writer is the user by number of the first service that writes the data.
func (a App) writer(data string) (uid, gid int, named bool) {
	for _, s := range a.Services {
		u, g, _ := strings.Cut(s.User, ":")
		n, err := strconv.Atoi(u)
		if err != nil || n <= 0 || !slices.ContainsFunc(s.Mounts, func(x Mount) bool { return x.Data == data && !x.ReadOnly }) {
			continue
		}
		gid, _ = strconv.Atoi(g)
		return n, max(gid, 0), true
	}
	return 0, 0, false
}

func (m *Manager) fill(ctx context.Context, a App, name string, root *os.Root, tmp string) error {
	for _, s := range a.Services {
		for _, x := range s.Mounts {
			if x.Data != name {
				continue
			}
			image := repository(s.Image) + "@" + s.Digest
			at, err := m.Run.Run(ctx, "", "podman", "image", "mount", image)
			if err != nil {
				return err
			}
			done, err := m.copyImage(ctx, strings.TrimSpace(at), strings.TrimPrefix(x.Target, "/"), root, tmp)
			_, _ = m.Run.Run(ctx, "", "podman", "image", "unmount", image)
			if err != nil || done {
				return err
			}
		}
	}
	if err := root.Mkdir(tmp, 0o755); err != nil {
		return err
	}
	uid, gid := m.owner(0, 0)
	return root.Lchown(tmp, uid, gid)
}

// copyImage copies a folder of an image, if it has one there.
func (m *Manager) copyImage(ctx context.Context, image, src string, root *os.Root, dst string) (bool, error) {
	from, err := os.OpenRoot(image)
	if err != nil {
		return false, err
	}
	defer from.Close()
	fi, err := from.Lstat(src)
	if err != nil || !fi.IsDir() {
		return false, nil // not there, or a link: an empty folder will do
	}
	c := &snapshots.Copier{From: from, To: root, Owner: m.owner}
	if err := c.Copy(ctx, src, dst); err != nil {
		return false, err
	}
	return true, nil
}

func (m *Manager) update(ctx context.Context, a *App) error {
	if a.Step == stepSwitch {
		// The power went while the new version was starting. Nobody knows what
		// it has done to the data: back.
		return m.back(ctx, a, errors.New("the computer was switched off during the update"))
	}
	services := slices.Clone(a.Services)
	old := digests(*a)
	changed, err := m.fetch(ctx, a, services, true)
	if err != nil {
		return err
	}
	if !a.HasData { // its installation did not work out
		if err := m.step(a, func(x *App) { x.Phase, x.Step, x.Services, x.Newer = PhaseInstalling, stepStart, services, false }); err != nil {
			return err
		}
		return m.install(ctx, a)
	}
	if !changed {
		return m.step(a, func(x *App) { x.Newer = false })
	}
	// The snapshot and what the record says of it go and come together: first
	// there is no way back, then there is the new one.
	gone := images(*a, true)
	if err := m.step(a, func(x *App) { x.Before, x.BeforeAt, x.Step = nil, time.Time{}, stepStart }); err != nil {
		return err
	}
	if err := m.down(ctx, *a, true); err != nil {
		return err
	}
	if err := m.keepData(ctx, *a); err != nil {
		err = errors.Join(why(ErrFailed, err), m.startAgain(ctx, *a))
		m.dropImages(ctx, gone)
		return err
	}
	if err := m.step(a, func(x *App) {
		x.Before, x.BeforeAt, x.Step, x.Services, x.Fetching = old, time.Now().UTC().Truncate(time.Second), stepSwitch, services, nil
	}); err != nil {
		return err
	}
	if err := m.startAgain(ctx, *a); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return m.back(ctx, a, err)
	}
	if err := m.step(a, func(x *App) { x.Newer, x.Step = false, "" }); err != nil {
		return err
	}
	m.dropImages(ctx, gone)
	return nil
}

func digests(a App) map[string]string {
	out := map[string]string{}
	for _, s := range a.Services {
		out[s.Name] = s.Digest
	}
	return out
}

// keepData in a snapshot.
func (m *Manager) keepData(ctx context.Context, a App) error {
	apps, err := m.appsDir(ctx, a.Pool, false)
	if err != nil {
		return err
	}
	dir, before := filepath.Join(apps, a.ID), filepath.Join(apps, beforePrefix+a.ID)
	if !realDir(dir) {
		return fmt.Errorf("%s is not a folder", dir)
	}
	// A snapshot has nothing of the subvolumes inside: what came back later
	// would be without them, and nobody would know.
	inside, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "list", "-o", dir)
	if err != nil {
		return err
	}
	if inside = strings.TrimSpace(inside); inside != "" {
		return fmt.Errorf("the app has made subvolumes, its data cannot be kept as a whole: %s", inside)
	}
	if err := m.dropSubvolume(ctx, before); err != nil {
		return err
	}
	_, err = m.Run.Run(ctx, "", "btrfs", "subvolume", "snapshot", "-r", dir, before)
	return err
}

// back to the version before, after an update that did not work out.
func (m *Manager) back(ctx context.Context, a *App, because error) error {
	if err := m.step(a, func(x *App) {
		if x.Because == "" {
			text := because.Error()
			x.Because = strings.ToValidUTF8(text[:min(len(text), 2*detailSize)], "")
		}
	}); err != nil {
		return err
	}
	if err := m.undo(ctx, a); err != nil {
		return err
	}
	return m.install(ctx, a)
}

// undo puts the images and the data of Before in place. Every step may have
// been done already. The app is down then, install goes on.
func (m *Manager) undo(ctx context.Context, a *App) error {
	if len(a.Before) == 0 {
		return errors.New("nothing to go back to")
	}
	apps, err := m.appsDir(ctx, a.Pool, false)
	if err != nil {
		return err
	}
	before, bad, dir := filepath.Join(apps, beforePrefix+a.ID), filepath.Join(apps, badPrefix+a.ID), filepath.Join(apps, a.ID)
	if !realDir(before) {
		return errors.New("the data of the version before is not there")
	}
	if err := m.down(ctx, *a, true); err != nil {
		return err
	}
	if _, err := os.Lstat(bad); errors.Is(err, fs.ErrNotExist) {
		if err := os.Rename(dir, bad); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
	}
	if err := m.dropSubvolume(ctx, dir); err != nil {
		return err
	}
	if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "snapshot", before, dir); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		// As it was: the pool is full, and the person can try again.
		err = errors.Join(err, os.Rename(bad, dir))
		if !a.Stopped {
			err = errors.Join(err, m.up(ctx, *a))
		}
		return why(ErrFailed, err)
	}
	bads := images(*a, false)
	if err := m.step(a, func(x *App) {
		x.Services = slices.Clone(x.Services)
		for i := range x.Services {
			if d := x.Before[x.Services[i].Name]; d != "" {
				x.Services[i].Digest = d
			}
		}
		// From here on it is an installation: the units still name the version
		// that is undone.
		x.Before, x.BeforeAt, x.Step, x.Phase = nil, time.Time{}, stepStart, PhaseInstalling
	}); err != nil {
		return err
	}
	for _, at := range []string{bad, before} {
		if err := m.dropSubvolume(ctx, at); err != nil {
			m.log().Warn("the data of a version stays", "at", at, "err", err)
		}
	}
	m.dropImages(ctx, bads)
	return nil
}

// dropSubvolume and those that an app has made inside.
func (m *Manager) dropSubvolume(ctx context.Context, at string) error {
	fi, err := os.Lstat(at)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err == nil && !fi.IsDir() {
		return os.Remove(at) // not of ours
	}
	_, err = m.Run.Run(ctx, "", "btrfs", "subvolume", "delete", "--recursive", at)
	return err
}

func (m *Manager) move(ctx context.Context, a *App) error {
	to := a.MoveTo
	if err := m.waitPool(ctx, to); err != nil {
		return why(ErrPoolAway, err)
	}
	if err := m.step(a, func(x *App) { x.Step = stepStart }); err != nil {
		return err
	}
	if err := m.down(ctx, *a, true); err != nil {
		return err
	}
	if err := m.copyTo(ctx, *a, to); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return errors.Join(why(ErrFailed, err), m.startAgain(ctx, *a))
	}
	// The app is down and does not start by itself until install has written
	// units with the new place.
	if err := m.step(a, func(x *App) {
		x.Pool, x.MoveTo, x.MoveFrom, x.Phase = to, "", x.Pool, PhaseInstalling
	}); err != nil {
		return err
	}
	return m.install(ctx, a)
}

// moveBack to the pool where the old copy still is.
func (m *Manager) moveBack(ctx context.Context, a *App, because error) error {
	_ = m.down(ctx, *a, true)
	apps := filepath.Join(m.Render.Pools, a.Pool, "apps")
	failed := filepath.Join(apps, movingPrefix+a.ID)
	if err := m.dropSubvolume(ctx, failed); err != nil {
		return err
	}
	if err := os.Rename(filepath.Join(apps, a.ID), failed); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	if err := m.step(a, func(x *App) { x.Pool, x.MoveFrom = x.MoveFrom, "" }); err != nil {
		return err
	}
	if err := m.dropSubvolume(ctx, failed); err != nil {
		m.log().Warn("the copy on the other pool stays", "app", a.ID, "err", err)
	}
	return why(ErrStayed, errors.Join(because, m.startAgain(ctx, *a)))
}

// dropOld copy of an app that has moved.
func (m *Manager) dropOld(ctx context.Context, a App) {
	apps, err := m.appsDir(ctx, a.MoveFrom, false)
	for _, n := range []string{a.ID, beforePrefix + a.ID} {
		if err == nil {
			err = m.dropSubvolume(ctx, filepath.Join(apps, n))
		}
	}
	if err != nil {
		m.log().Warn("the old place stays", "app", a.ID, "err", err)
	}
}

func (m *Manager) copyTo(ctx context.Context, a App, pool string) (err error) {
	old := m.Render.Dir(a.Pool, a.ID)
	if !realDir(old) {
		return fmt.Errorf("the data of %s is not on the pool %s", a.ID, a.Pool)
	}
	apps, err := m.appsDir(ctx, pool, true)
	if err != nil {
		return err
	}
	tmp, dir := filepath.Join(apps, movingPrefix+a.ID), filepath.Join(apps, a.ID)
	// Both are of this move, cut off earlier: Move looked that no app was there.
	for _, x := range []string{tmp, dir} {
		if err := m.dropSubvolume(ctx, x); err != nil {
			return err
		}
	}
	defer func() {
		if err != nil && ctx.Err() == nil {
			_ = m.dropSubvolume(ctx, tmp)
		}
	}()
	if _, err := m.Run.Run(ctx, "", "btrfs", "subvolume", "create", tmp); err != nil {
		return err
	}
	from, err := os.OpenRoot(old)
	if err != nil {
		return err
	}
	defer from.Close()
	to, err := os.OpenRoot(tmp)
	if err != nil {
		return err
	}
	defer to.Close()
	var total int64
	if err := fs.WalkDir(from.FS(), ".", func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.Type().IsRegular() {
			fi, err := d.Info()
			if err != nil {
				return err
			}
			total += fi.Size()
		}
		return ctx.Err()
	}); err != nil {
		return err
	}
	if _, free, _ := m.Usage(filepath.Dir(apps)); free < uint64(total)+poolSpare {
		return syscall.ENOSPC
	}
	names, err := fs.ReadDir(from.FS(), ".")
	if err != nil {
		return err
	}
	c := &snapshots.Copier{From: from, To: to}
	for _, n := range names {
		if err := c.Copy(ctx, n.Name(), n.Name()); err != nil {
			return err
		}
		if n.IsDir() { // the record beside them is not for containers
			if err := m.label(ctx, filepath.Join(tmp, n.Name())); err != nil {
				return err
			}
		}
	}
	if c.Skipped > 0 {
		m.log().Info("special files were left out", "app", a.ID, "count", c.Skipped)
	}
	if _, err := m.Run.Run(ctx, "", "btrfs", "filesystem", "sync", filepath.Dir(apps)); err != nil {
		return err
	}
	return os.Rename(tmp, dir)
}

// remove the app; it goes on until everything is gone.
func (m *Manager) remove(ctx context.Context, a App) error {
	_ = m.down(ctx, a, true)
	for _, d := range []string{filepath.Join(m.Render.Quadlets, a.ID), filepath.Join(m.Render.State, a.ID)} {
		if err := os.RemoveAll(d); err != nil {
			return err
		}
	}
	for _, u := range []string{a.Target(), a.foldersUnit()} {
		if err := os.Remove(filepath.Join(m.Render.Units, u)); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
	}
	if _, err := m.Run.Run(ctx, "", "systemctl", "daemon-reload"); err != nil {
		return err
	}
	// Many programs answer a stop with an error code: systemd remembers those.
	_, _ = m.Run.Run(ctx, "", "systemctl", append([]string{"reset-failed"}, m.serviceUnits(a)...)...)
	_, _ = m.Run.Run(ctx, "", "podman", "network", "rm", "--force", a.unit())
	if m.there(a.Pool) {
		gone := []string{beforePrefix + a.ID, badPrefix + a.ID, movingPrefix + a.ID}
		if a.Erase {
			gone = append(gone, a.ID)
		}
		apps, err := m.appsDir(ctx, a.Pool, false)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		for _, n := range gone {
			if err != nil {
				break // it never had a folder there
			}
			if err := m.dropSubvolume(ctx, filepath.Join(apps, n)); err != nil {
				return err
			}
		}
	}
	if err := m.locked(func() error { return os.Remove(m.record(a.ID)) }); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	m.dropImages(ctx, slices.Concat(images(a, false), images(a, true), a.Fetching))
	m.log().Info("app removed", "id", a.ID, "data erased", a.Erase)
	return nil
}
