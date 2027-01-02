// SPDX-License-Identifier: MPL-2.0

package files

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"log/slog"
	"net"
	"os"
	"slices"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// Operations. One connection is one of them: a JSON line of the daemon, with
// the bytes of a file after it for OpPut; JSON lines back, the last one
// without Progress, with the bytes of a file after it for OpRead and OpZip.
const (
	OpPlaces   = "places"
	OpList     = "list"
	OpStat     = "stat"
	OpRead     = "read"
	OpZip      = "zip"
	OpMkdir    = "mkdir"
	OpDelete   = "delete"
	OpRestore  = "restore"
	OpErase    = "erase"
	OpMove     = "move"
	OpHave     = "have"
	OpPut      = "put"
	OpForget   = "forget"
	OpVersions = "versions"
	OpRevert   = "revert"
)

// Request of the daemon.
type Request struct {
	Ticket string `json:"ticket"`
	Op     string `json:"op"`
	Place  string `json:"place,omitempty"`
	Path   string `json:"path,omitempty"`
	// Trash: Path is in the trash of the place (OpList).
	Trash bool `json:"trash,omitempty"`
	// Version of Path (OpStat, OpRead, OpRevert).
	Version string `json:"version,omitempty"`
	// Names in the folder Path (OpZip).
	Names []string `json:"names,omitempty"`
	// Name of a new folder, or the new name of what is moved.
	Name string `json:"name,omitempty"`
	// To and Dir: the place and the folder Path goes to (OpMove).
	To   string `json:"to,omitempty"`
	Dir  string `json:"dir,omitempty"`
	Copy bool   `json:"copy,omitempty"`
	// Taken: what to do when a name is taken.
	Taken string    `json:"taken,omitempty"`
	Size  int64     `json:"size,omitempty"`
	Time  time.Time `json:"time,omitzero"`
	// Offset and Length of what is read or written; no Length: to the end.
	Offset int64 `json:"offset,omitempty"`
	Length int64 `json:"length,omitempty"`
}

// Reply of the helper.
type Reply struct {
	// Error is a code, "" when it is done.
	Error    string    `json:"error,omitempty"`
	Progress *Progress `json:"progress,omitempty"`
	Places   []Place   `json:"places,omitempty"`
	Entries  []Entry   `json:"entries,omitempty"`
	More     bool      `json:"more,omitempty"`
	Versions []Version `json:"versions,omitempty"`
	Entry    *Entry    `json:"entry,omitempty"`
	// Path something has now.
	Path string `json:"path,omitempty"`
	// Have bytes of an upload are here; Done: all of them.
	Have int64 `json:"have,omitempty"`
	Done bool  `json:"done,omitempty"`
}

// Codes of errors.
var codes = []struct {
	err  error
	code string
}{
	{authhelper.ErrTicket, "unauthorized"}, {ErrPath, "not_found"}, {ErrGone, "gone"}, {ErrReadOnly, "read_only"}, {ErrName, "bad_name"},
	{ErrNoRoom, "no_room"}, {ErrBusy, "busy"}, {ErrInside, "inside"}, {ErrHolds, "holds"}, {ErrLeft, "left"}, {ErrOffset, "offset"}, {ErrExists, "exists"},
	{unix.ENOSPC, "no_room"}, {unix.EDQUOT, "no_room"}, {unix.EROFS, "read_only"}, {unix.ENAMETOOLONG, "bad_name"}, {unix.ENOTDIR, "not_found"}, {unix.EISDIR, "not_found"},
	{fs.ErrExist, "exists"}, {unix.ENOTEMPTY, "exists"}, {fs.ErrNotExist, "not_found"}, {fs.ErrPermission, "denied"}, {context.Canceled, "stopped"},
}

// Code of err for people; "" for none.
func Code(err error) string {
	if err == nil {
		return ""
	}
	for _, c := range codes {
		if errors.Is(err, c.err) {
			return c.code
		}
	}
	// A link that leads out of the folder: os.Root has no name for this error.
	if pe := (*fs.PathError)(nil); errors.As(err, &pe) && pe.Err.Error() == "path escapes from parent" {
		return "not_found"
	}
	return "failed"
}

// Helper answers one connection as root, until it knows who asks.
type Helper struct {
	Key      []byte
	Accounts auth.GroupFiles
	Settings func() (samba.Settings, error)
	// Become the person for the rest of this process.
	Become func(uid, gid int, groups []int) error
	// Places of a person (Places; tests put others here).
	Places func(samba.Settings, string) []Place
	Log    *slog.Logger
}

// Become gives up root for good.
func Become(uid, gid int, groups []int) error {
	if uid < authhelper.DefaultPolicy.MinUID || gid <= 0 {
		return errors.New("not a person")
	}
	if err := errors.Join(syscall.Setgroups(groups), syscall.Setresgid(gid, gid, gid), syscall.Setresuid(uid, uid, uid)); err != nil {
		return err
	}
	if syscall.Getuid() != uid || syscall.Geteuid() != uid || syscall.Setuid(0) == nil {
		return errors.New("still root")
	}
	syscall.Umask(0)
	return nil
}

const maxRequest = 1 << 20

// Serve one connection.
func (h *Helper) Serve(ctx context.Context, conn net.Conn) error {
	in := bufio.NewReaderSize(conn, 256<<10)
	_ = conn.SetReadDeadline(time.Now().Add(20 * time.Second))
	line, err := readLine(in, maxRequest)
	if err != nil {
		return err
	}
	_ = conn.SetReadDeadline(time.Time{})
	out := json.NewEncoder(conn)
	var req Request
	if err := json.Unmarshal(line, &req); err != nil {
		return out.Encode(Reply{Error: "bad_request"})
	}
	user, list, err := h.become(&req)
	if err != nil {
		if Code(err) == "failed" {
			h.Log.Error("files", "op", req.Op, "user", user, "err", err)
		}
		return out.Encode(Reply{Error: Code(err)})
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	if req.Op != OpPut {
		// The daemon says no more: the end is that it went away.
		go func() {
			_, _ = io.Copy(io.Discard, in)
			cancel()
		}()
	}
	return gone(h.do(ctx, req, user, list, in, conn, out))
}

func readLine(r *bufio.Reader, limit int) ([]byte, error) {
	var line []byte
	for {
		part, err := r.ReadSlice('\n')
		line = append(line, part...)
		if err == nil {
			return line, nil
		}
		if !errors.Is(err, bufio.ErrBufferFull) {
			return nil, err
		}
		if len(line) > limit {
			return nil, errors.New("the request is too long")
		}
	}
}

func find(list []Place, id string) (Place, error) {
	i := slices.IndexFunc(list, func(p Place) bool { return p.ID == id })
	if i < 0 {
		return Place{}, ErrPath
	}
	return list[i], nil
}

// become the person of the ticket. Before that, what only root may do: the
// settings, and the folder of the trash.
func (h *Helper) become(req *Request) (string, []Place, error) {
	user, uid, err := authhelper.ReadTicket(h.Key, req.Ticket, time.Now())
	if err != nil {
		return "", nil, err
	}
	a, ok := h.Accounts.Account(user)
	// As over Samba: the administrators too, in the group of the family or not.
	member := slices.ContainsFunc(samba.NASGroups, func(g string) bool { _, in := a.Groups[g]; return in })
	if !ok || a.UID != uid || !member {
		return user, nil, authhelper.ErrTicket // deleted since, or made anew
	}
	family, ok := h.Accounts.GroupID(samba.UsersGroup)
	if !ok {
		return user, nil, errors.New("no group " + samba.UsersGroup)
	}
	a.Groups[samba.UsersGroup] = family // the "force group" of the shares
	s, err := h.Settings()
	if err != nil {
		return user, nil, err
	}
	list := h.Places(s, user)
	// New files belong to the family, except one's own.
	gid := family
	target := req.Place
	if req.Op == OpMove {
		target = req.To
	}
	if target == "home" {
		gid = a.GID
	}
	if slices.Contains([]string{OpDelete, OpPut, OpMove, OpRevert}, req.Op) {
		p, err := find(list, target)
		if err != nil {
			return user, nil, err
		}
		if !p.Write {
			return user, nil, ErrReadOnly
		}
		f, err := Open(p, user)
		if err != nil {
			return user, nil, err
		}
		at := req.Path
		if req.Op == OpMove {
			at = req.Dir + "/x"
		}
		err = f.Prepare(at, family)
		f.Close()
		if err != nil && Code(err) != "not_found" { // told later, by the operation
			return user, nil, err
		}
	}
	var groups []int
	for _, g := range a.Groups {
		groups = append(groups, g)
	}
	return user, list, h.Become(a.UID, gid, groups)
}

func (h *Helper) do(ctx context.Context, req Request, user string, list []Place, in io.Reader, conn net.Conn, out *json.Encoder) error {
	fail := func(err error) error {
		if Code(err) == "failed" {
			h.Log.Error("files", "op", req.Op, "user", user, "place", req.Place, "err", err)
		}
		return out.Encode(Reply{Error: Code(err)})
	}
	if req.Op == OpPlaces {
		return out.Encode(Reply{Places: list})
	}
	p, err := find(list, req.Place)
	if err != nil {
		return fail(err)
	}
	f, err := Open(p, user)
	if err != nil {
		return fail(err)
	}
	defer f.Close()

	var last time.Time
	tell := func(p Progress) {
		if time.Since(last) > 300*time.Millisecond {
			last = time.Now()
			_ = out.Encode(Reply{Progress: &p})
		}
	}
	var r Reply
	u := Upload{Path: req.Path, Size: req.Size, Time: req.Time, Taken: req.Taken}
	switch req.Op {
	case OpList:
		if req.Trash {
			r.Entries, r.More, err = f.InTrash(req.Path)
		} else {
			r.Entries, r.More, err = f.List(req.Path)
		}
	case OpStat, OpRead:
		open := f.File
		if req.Version != "" {
			open = func(p string) (*os.File, fs.FileInfo, error) { return f.Version(p, req.Version) }
		}
		file, fi, err := open(req.Path)
		if err != nil {
			return fail(err)
		}
		defer file.Close()
		e := entry(fi)
		if err := out.Encode(Reply{Entry: &e}); err != nil || req.Op == OpStat {
			return err
		}
		if _, err := file.Seek(req.Offset, io.SeekStart); err != nil {
			return err
		}
		if req.Length > 0 {
			_, err = io.Copy(conn, io.LimitReader(file, req.Length))
		} else {
			_, err = io.Copy(conn, file)
		}
		return gone(err)
	case OpZip:
		dir, err := clean(req.Path)
		if err == nil {
			for _, n := range req.Names {
				if ValidName(n) == nil || err != nil {
					continue
				}
				_, err = f.root.Lstat(dir + "/" + n) // an old name that is no good any more
			}
		}
		if err != nil {
			return fail(err)
		}
		if err := out.Encode(Reply{}); err != nil {
			return err
		}
		return gone(f.Zip(ctx, req.Path, req.Names, conn))
	case OpMkdir:
		err = f.Mkdir(req.Path, req.Name)
	case OpDelete:
		err = f.Delete(req.Path)
	case OpRestore:
		r.Path, err = f.Restore(req.Path)
	case OpErase:
		err = f.Erase(req.Path)
	case OpMove:
		to := f
		if req.To != req.Place {
			p, perr := find(list, req.To)
			if perr != nil {
				return fail(perr)
			}
			if to, err = Open(p, user); err != nil {
				return fail(err)
			}
			defer to.Close()
		}
		r.Path, err = f.Move(ctx, req.Path, to, req.Dir, req.Name, req.Copy, req.Taken, tell)
	case OpHave:
		r.Have, r.Done, err = f.Have(u)
	case OpPut:
		r.Have, r.Path, err = f.Put(u, req.Offset, io.LimitReader(in, req.Length))
		r.Done = r.Path != ""
		if errors.Is(err, ErrOffset) {
			r.Error = Code(err)
			return out.Encode(r)
		}
	case OpForget:
		err = f.Forget(u)
	case OpVersions:
		r.Versions, err = f.VersionsOf(req.Path)
	case OpRevert:
		err = f.RestoreVersion(ctx, req.Path, req.Version, tell)
	default:
		return out.Encode(Reply{Error: "bad_request"})
	}
	if err != nil {
		return fail(err)
	}
	return out.Encode(r)
}

// gone: whoever was downloading or uploading stopped; that is no error.
func gone(err error) error {
	if errors.Is(err, unix.EPIPE) || errors.Is(err, unix.ECONNRESET) || errors.Is(err, context.Canceled) {
		return nil
	}
	return err
}
