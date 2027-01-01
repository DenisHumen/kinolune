// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// SourceServer is what the media server knows: people, what they watched,
// its settings and keys. Not the films and nothing it can make again.
const SourceServer = "server"

const mediaUnit = "alpha-media.service"

// MediaServer is where the media server keeps its things.
type MediaServer struct {
	Data      string // the service's data folder (a link: DynamicUser=)
	Config    string // /etc/alpha-media
	MachineID string // /etc/machine-id
	DropIn    string // settings of the unit after a move from another machine
	Live      string // the data folder is mounted here for its owner to read
	Helper    string // alpha-copy-sqlite
	// Settle: how long the server must run after a restore to be believed.
	Settle time.Duration
}

// DefaultMediaServer of the OS.
func DefaultMediaServer() MediaServer {
	return MediaServer{Data: "/var/lib/alpha-media", Config: "/etc/alpha-media", MachineID: "/etc/machine-id",
		DropIn: "/etc/systemd/system/alpha-media.service.d/50-restored.conf", Live: "/run/alphabackup-media",
		Helper: "/usr/libexec/alpha/alpha-copy-sqlite", Settle: 12 * time.Second}
}

func (s MediaServer) exists() bool {
	fi, err := os.Stat(s.Data)
	return err == nil && fi.IsDir()
}

// ownID: the keys of the media server open only together with the id of the
// machine they were made on (pa-secrets). After a move the server is shown
// that id, kept here.
func (s MediaServer) ownID() string { return filepath.Join(s.Config, "machine-id") }

// madeAgain: folders the server fills itself.
var madeAgain = []string{"cache", "optimized"}

// copyMediaServer into dir: the databases as of one moment, without stopping
// the server.
func (m *Manager) copyMediaServer(ctx context.Context, dir string) (err error) {
	s := m.Server
	if err := os.RemoveAll(dir); err != nil {
		return err
	}
	data := filepath.Join(dir, "data")
	if err := os.MkdirAll(data, 0o700); err != nil {
		return err
	}
	fi, err := os.Stat(s.Data)
	if err != nil {
		return err
	}
	uid, gid := ownerOf(fi)
	// Its real folder is closed to everyone but root, the owner included.
	if err := os.MkdirAll(s.Live, 0o755); err != nil {
		return err
	}
	if _, err := m.run(ctx, "mount", "-o", "bind", s.Data, s.Live); err != nil {
		return err
	}
	defer func() {
		_, e := m.run(context.WithoutCancel(ctx), "umount", s.Live)
		err = errors.Join(err, e)
	}()
	// The server is reached from the network: nothing it left here may lead
	// root out of this folder.
	root, err := os.OpenRoot(s.Live)
	if err != nil {
		return err
	}
	defer root.Close()
	err = fs.WalkDir(root.FS(), ".", func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if errors.Is(err, fs.ErrNotExist) {
				return nil // deleted since
			}
			return err
		}
		if d.IsDir() {
			if slices.Contains(madeAgain, p) {
				return fs.SkipDir
			}
			return os.MkdirAll(filepath.Join(data, p), 0o700)
		}
		if !d.Type().IsRegular() || p == "server.lock" || partOfDatabase(root, p) {
			return nil
		}
		return m.copyServerFile(ctx, root, p, filepath.Join(data, p), uid, gid)
	})
	if err != nil {
		return err
	}
	id := s.ownID()
	if _, err := os.Stat(id); errors.Is(err, fs.ErrNotExist) {
		id = s.MachineID
	}
	b, err := os.ReadFile(id)
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, "machine-id"), b, 0o600)
}

func isDatabase(root *os.Root, p string) bool {
	f, err := root.Open(p)
	if err != nil {
		return false
	}
	defer f.Close()
	b := make([]byte, 16)
	_, err = io.ReadFull(f, b)
	return err == nil && string(b) == "SQLite format 3\x00"
}

// partOfDatabase: the log of a database, which is in its copy already.
func partOfDatabase(root *os.Root, p string) bool {
	for _, end := range []string{"-wal", "-shm", "-journal"} {
		if base, ok := strings.CutSuffix(p, end); ok && isDatabase(root, base) {
			return true
		}
	}
	return false
}

func (m *Manager) copyServerFile(ctx context.Context, root *os.Root, p, to string, uid, gid int) (err error) {
	out, err := os.OpenFile(to, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, out.Close()) }()
	if isDatabase(root, p) {
		if err := m.copyDatabase(ctx, filepath.Join(m.Server.Live, p), out, uid, gid); err != nil {
			return fmt.Errorf("media server database %s: %w", p, err)
		}
		return nil
	}
	in, err := root.Open(p)
	if errors.Is(err, fs.ErrNotExist) {
		return os.Remove(to)
	}
	if err != nil {
		return err
	}
	defer in.Close()
	_, err = io.Copy(out, in)
	return err
}

// copyDatabase as its owner: root does not open files made by a program that
// is reached from the network.
func (m *Manager) copyDatabase(ctx context.Context, file string, out io.Writer, uid, gid int) error {
	cmd := exec.CommandContext(ctx, m.Server.Helper, file)
	cmd.Env = []string{"PATH=/usr/sbin:/usr/bin", "LANG=C.UTF-8"}
	cmd.Dir = "/"
	cmd.WaitDelay = 5 * time.Second
	if os.Geteuid() == 0 {
		cmd.SysProcAttr = &syscall.SysProcAttr{Credential: &syscall.Credential{Uid: uint32(uid), Gid: uint32(gid)}}
	}
	var text tail
	cmd.Stdout, cmd.Stderr = out, &text
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("%w: %s", err, text.text())
	}
	return nil
}

func (m *Manager) mediaStage(id string) string { return m.file("media-" + id) }

// mediaBefore is where the data of before the last restore is kept.
func mediaBefore(data string) string { return data + ".before-restore" }

// mediaLeft: the folders of restores beside the data.
func (m *Manager) mediaLeft() string {
	data, err := filepath.EvalSymlinks(m.Server.Data)
	if err != nil {
		data = m.Server.Data
	}
	return filepath.Join(filepath.Dir(data), ".restore-*")
}

// restoreMediaServer puts the data in place of the present one. If the server
// does not run with it (the copy is of a newer version), everything goes back.
func (m *Manager) restoreMediaServer(ctx context.Context, env []string, r *Restore) (err error) {
	s, clean := m.Server, context.WithoutCancel(ctx)
	data, err := filepath.EvalSymlinks(s.Data)
	if err != nil {
		return err
	}
	fi, err := os.Stat(data)
	if err != nil {
		return err
	}
	uid, gid := ownerOf(fi)
	stage := filepath.Join(filepath.Dir(data), ".restore-"+r.ID)
	if err := os.Mkdir(stage, 0o700); err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	files := filepath.Join(stage, "files")
	if err := m.Restic(ctx, env, nil, "restore", r.Copy+":"+path.Join(sourceRoot, SourceServer), "--target", files); err != nil {
		return err
	}
	fresh := filepath.Join(files, "data")
	err = filepath.WalkDir(fresh, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if !d.IsDir() {
			r.Files++
		}
		return os.Lchown(p, uid, gid)
	})
	if err != nil {
		return err
	}
	undoID, err := m.adoptMachineID(files)
	if err != nil {
		return err
	}
	systemctl := func(args ...string) error {
		out, err := m.run(clean, "systemctl", args...)
		if err != nil {
			return fmt.Errorf("systemctl %s: %w: %s", args[0], err, strings.TrimSpace(out))
		}
		return nil
	}
	before := mediaBefore(data)
	if err := errors.Join(systemctl("stop", mediaUnit), os.RemoveAll(before)); err != nil {
		return errors.Join(err, undoID(), systemctl("start", mediaUnit))
	}
	if err := os.Rename(data, before); err != nil {
		return errors.Join(err, undoID(), systemctl("start", mediaUnit))
	}
	err = errors.Join(os.Rename(fresh, data), systemctl("daemon-reload"), systemctl("start", mediaUnit))
	if err == nil {
		err = m.mediaRuns(clean)
	}
	if err != nil {
		m.log().Error("the media server does not run with the restored data; the present data goes back", "err", err)
		return errors.Join(failed(FailOther, "the media server does not run with this copy (is it of a newer version?), nothing has changed: %w", err),
			systemctl("stop", mediaUnit), os.RemoveAll(data), os.Rename(before, data), undoID(), systemctl("daemon-reload"), systemctl("start", mediaUnit))
	}
	r.Where = s.Data
	return nil
}

// adoptMachineID shows the media server the machine id its keys were made
// with; undo puts back what was there.
func (m *Manager) adoptMachineID(files string) (undo func() error, err error) {
	s := m.Server
	old := map[string][]byte{}
	for _, f := range []string{s.ownID(), s.DropIn} {
		b, err := os.ReadFile(f)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
		if err == nil {
			old[f] = b
		}
	}
	undo = func() error {
		var errs []error
		for _, f := range []string{s.ownID(), s.DropIn} {
			if b, ok := old[f]; ok {
				errs = append(errs, samba.WriteAtomic(f, b, 0o644))
			} else if err := os.Remove(f); err != nil && !errors.Is(err, fs.ErrNotExist) {
				errs = append(errs, err)
			}
		}
		return errors.Join(errs...)
	}
	want, err := os.ReadFile(filepath.Join(files, "machine-id"))
	if errors.Is(err, fs.ErrNotExist) {
		return undo, nil
	}
	if err != nil {
		return nil, err
	}
	have, err := os.ReadFile(s.MachineID)
	if err != nil {
		return nil, err
	}
	if bytes.Equal(bytes.TrimSpace(want), bytes.TrimSpace(have)) {
		// Back on the machine the copy is of.
		for _, f := range []string{s.DropIn, s.ownID()} {
			if err := os.Remove(f); err != nil && !errors.Is(err, fs.ErrNotExist) {
				return nil, errors.Join(err, undo())
			}
		}
		return undo, nil
	}
	text := fmt.Sprintf("# Made by the Kinolune admin (DIST-027): the media server was restored from a\n# copy of another machine, and its keys open only with the id of that one.\n[Service]\nBindReadOnlyPaths=%s:%s\n", s.ownID(), s.MachineID)
	for _, d := range []string{s.Config, filepath.Dir(s.DropIn)} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			return nil, err
		}
	}
	if err := errors.Join(samba.WriteAtomic(s.ownID(), want, 0o644), samba.WriteAtomic(s.DropIn, []byte(text), 0o644)); err != nil {
		return nil, errors.Join(err, undo())
	}
	return undo, nil
}

// mediaRuns: the server runs and has not been started again by systemd.
func (m *Manager) mediaRuns(ctx context.Context) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(m.Server.Settle):
	}
	out, err := m.run(ctx, "systemctl", "show", "-p", "ActiveState,NRestarts", mediaUnit)
	if err != nil {
		return err
	}
	ls := strings.Fields(out)
	if !slices.Contains(ls, "ActiveState=active") || !slices.Contains(ls, "NRestarts=0") {
		return fmt.Errorf("%s: %s", mediaUnit, strings.Join(ls, " "))
	}
	return nil
}
