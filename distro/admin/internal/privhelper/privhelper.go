// SPDX-License-Identifier: MPL-2.0

// Package privhelper is the root helper of the admin backend for what has no
// D-Bus API with polkit: OS users of the NAS, the Samba password database
// and configuration, and SSH on/off (DIST-018, ADR-0172).
//
// The helper (cmd/alpha-admin-priv) is started by systemd for each
// connection on /run/alpha-admin/priv.sock (alpha-admin-priv.socket,
// Accept=yes, socket 0600 alpha-admin, SO_PEERCRED checked again), exactly
// like alpha-admin-auth. It accepts only the fixed operations below, never
// commands, paths or configuration text. Changes to users need the password
// of an administrator (the acting one), which the helper checks with PAM
// itself, so a compromised web daemon alone cannot create administrators.
//
// Protocol: one JSON line each way (Request, Response).
package privhelper

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/disks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/ups"
)

// Operations.
const (
	OpUsers        = "users"
	OpUserCreate   = "user_create"
	OpUserPassword = "user_password"
	OpUserAdmin    = "user_admin"
	OpUserDelete   = "user_delete"
	OpSambaSync    = "samba_sync"
	OpSharingGet   = "sharing_get"
	OpSharingSet   = "sharing_set"
	OpSSHGet       = "ssh_get"
	OpSSHSet       = "ssh_set"
	// The charge at which the server turns off in a power cut (DIST-076).
	OpUPSSet = "ups_set"
	// OpPoolCreate wipes the chosen disks and builds a data pool (DIST-015);
	// needs an administrator's password.
	OpPoolCreate = "pool_create"
	// OpPoolStatus reports the health of every pool (DIST-017).
	OpPoolStatus = "pool_status"
	// OpPoolReplace puts a new disk in place of a failed one (DIST-017);
	// needs an administrator's password.
	OpPoolReplace = "pool_replace"
)

// StorageOps are done by the storage helper only.
var StorageOps = slices.Concat([]string{OpPoolCreate, OpPoolStatus, OpPoolReplace}, poolOps, archiveOps, diskOps)

// Error codes of Response.Error.
const (
	CodeDenied     = "denied"      // the administrator's password is wrong
	CodeBadRequest = "bad_request" // invalid name, password, field
	CodeNotFound   = "not_found"   // no such user
	CodeConflict   = "conflict"    // exists, last administrator, yourself
	CodeFailed     = "failed"      // a system command failed
	CodePoolFull   = "pool_full"   // too little free space to replace a disk
	CodePlace      = "place"       // the place for copies refused; the message starts with why
)

// Password limits.
const (
	MinPassword = 8
	MaxPassword = authhelper.MaxPassword
	maxFullName = 64
	maxLine     = 512 << 10 // an app with many containers
)

// Request is what the daemon sends.
type Request struct {
	Op string `json:"op"`
	// Actor and ActorPassword: the administrator who asks (user changes).
	Actor         string          `json:"actor,omitempty"`
	ActorPassword string          `json:"actor_password,omitempty"`
	User          string          `json:"user,omitempty"`
	FullName      string          `json:"full_name,omitempty"`
	Password      string          `json:"password,omitempty"`
	Admin         *bool           `json:"admin,omitempty"`
	Settings      *samba.Settings `json:"settings,omitempty"`
	Enabled       *bool           `json:"enabled,omitempty"`
	// Pool, Goal, Disks: OpPoolCreate (name, storage goal, /dev paths).
	Pool  string   `json:"pool,omitempty"`
	Goal  string   `json:"goal,omitempty"`
	Disks []string `json:"disks,omitempty"`
	// Devids: btrfs' numbers of disks to take out; UUID: OpPoolAttach.
	Devids []int  `json:"devids,omitempty"`
	Title  string `json:"title,omitempty"`
	UUID   string `json:"uuid,omitempty"`
	// Encrypt the disks of a new pool. Key: the recovery key of one that is
	// connected; Exposed: it may lie on a system disk that is not encrypted
	// (DIST-063).
	Encrypt bool   `json:"encrypt,omitempty"`
	Key     string `json:"key,omitempty"`
	Exposed bool   `json:"exposed,omitempty"`
	// Slot: which disk of an archive (DIST-023).
	Slot string `json:"slot,omitempty"`
	// Versions of files and backups (DIST-027).
	SnapshotRef
	Replace bool           `json:"replace,omitempty"`
	Backup  *BackupRequest `json:"backup,omitempty"`
	// EraseCopies: also disks that hold backup copies of Kinolune may go
	// (backup_format, pool_create, pool_replace).
	EraseCopies bool `json:"erase_copies,omitempty"`
	// Shared folders (DIST-047). Adopt: files that a removed folder of this
	// name left are the new folder; Erase: the files go with the folder.
	Folder *samba.Folder `json:"folder,omitempty"`
	Adopt  bool          `json:"adopt,omitempty"`
	Erase  bool          `json:"erase,omitempty"`
	// Library: a library on its way to another pool (DIST-048).
	Library *LibraryMove `json:"library,omitempty"`
	// One disk (DIST-070). Full: all of it, and for a switch: on. Bays: the
	// number of the bay by device, 0 for none.
	Full bool           `json:"full,omitempty"`
	Bays map[string]int `json:"bays,omitempty"`
	// Apps (DIST-050).
	App *AppRequest `json:"app,omitempty"`
	// Notify: OpNotifySet, OpNotifyTest (By: one of its ways), DIST-073.
	Notify *notify.Settings `json:"notify,omitempty"`
	By     string           `json:"by,omitempty"`
	// UPS: OpUPSSet.
	UPS *ups.Settings `json:"ups,omitempty"`
	// Machine: OpMachineSet.
	Machine *Machine `json:"machine,omitempty"`
	// Access to folders by id: OpUserFolders, OpUserCreate (DIST-075).
	Access map[string]string `json:"access,omitempty"`
}

// User is a person's account on the NAS.
type User struct {
	Name     string `json:"name"`
	FullName string `json:"full_name"`
	UID      int    `json:"uid"`
	// Admin: member of an administrator group (wheel, alpha-admin).
	Admin bool `json:"admin"`
	// NAS: may use the shares (alpha-users, wheel, alpha-admin).
	NAS bool `json:"nas"`
	// Samba: has a Samba password, i.e. can log in to the shares.
	Samba bool `json:"samba"`
}

// SSHState is the SSH server's state.
type SSHState struct {
	Enabled bool `json:"enabled"`
	Active  bool `json:"active"`
	// AuthorizedKeys counts keys of root and of the users (keys only:
	// password log-in is off).
	AuthorizedKeys int `json:"authorized_keys"`
	// Keys that a person can recognise (DIST-067).
	Keys []SSHKey `json:"keys"`
}

// Response is what the helper answers.
type Response struct {
	OK       bool            `json:"ok"`
	Error    string          `json:"error,omitempty"`
	Message  string          `json:"message,omitempty"`
	Users    []User          `json:"users,omitempty"`
	Settings *samba.Settings `json:"settings,omitempty"`
	// FolderStates by id of the folder, with Settings.
	FolderStates map[string]FolderState `json:"folder_states,omitempty"`
	SSH          *SSHState              `json:"ssh,omitempty"`
	Plan         *storage.Plan          `json:"plan,omitempty"`
	// Health of each pool by name (OpPoolStatus, OpPoolReplace).
	Health map[string]storage.Health `json:"health,omitempty"`
	// DIST-046.
	ChangePlan *storage.ChangePlan `json:"change_plan,omitempty"`
	Contents   *PoolContents       `json:"contents,omitempty"`
	Found      []storage.Found     `json:"found,omitempty"`
	// CanEncrypt: this system can keep the keys of encrypted pools
	// (OpPoolStatus, DIST-063).
	CanEncrypt bool `json:"can_encrypt,omitempty"`
	// DIST-023.
	Archives      []archive.Status `json:"archives,omitempty"`
	FoundArchives []archive.Found  `json:"found_archives,omitempty"`
	// DIST-027. Done: the snapshot or the path that was made; Kept: where
	// what was written during a restore is.
	Snapshots []snapshots.Subvolume `json:"snapshots,omitempty"`
	Files     *snapshots.Listing    `json:"files,omitempty"`
	Done      string                `json:"done,omitempty"`
	Kept      string                `json:"kept,omitempty"`
	Backups   *BackupState          `json:"backups,omitempty"`
	Backup    *backup.View          `json:"backup,omitempty"`
	// RecoveryKey of a copy or of an encrypted pool: it is told once.
	RecoveryKey string             `json:"recovery_key,omitempty"`
	Folders     []string           `json:"folders,omitempty"`
	Host        *backup.OtherHost  `json:"host,omitempty"`
	Inspection  *backup.Inspection `json:"inspection,omitempty"`
	Restore     *backup.Restore    `json:"restore,omitempty"`
	// Notify: where notices go, without the password (DIST-073).
	Notify *NotifyState `json:"notify,omitempty"`
	// DIST-068.
	Machine *Machine `json:"machine,omitempty"`
	// DIST-071.
	NetProbe *NetProbe `json:"net_probe,omitempty"`
	// DIST-048.
	LibraryMove *LibraryMove `json:"library_move,omitempty"`
	// DIST-050. Problems: the app was not taken, and why.
	Apps     *AppState         `json:"apps,omitempty"`
	App      *apps.App         `json:"app,omitempty"`
	Problems []apps.Problem    `json:"problems,omitempty"`
	Log      []apps.Line       `json:"log,omitempty"`
	Secrets  map[string]string `json:"secrets,omitempty"`
	// DIST-075.
	SMB []SMBClient `json:"smb,omitempty"`
}

// Runner runs a system command without a shell; stdin carries secrets and
// is never logged.
type Runner interface {
	Run(ctx context.Context, stdin string, name string, args ...string) (string, error)
}

// ExecRunner runs real commands.
type ExecRunner struct{}

// Run implements Runner.
func (ExecRunner) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Stdin = strings.NewReader(stdin)
	cmd.Env = []string{"PATH=/usr/sbin:/usr/bin", "LANG=C.UTF-8"}
	// What a command says besides its answer must not get into the answer:
	// smbstatus warns about the network this unit has not, and its JSON could
	// not be read (DIST-075).
	var answer, all bytes.Buffer
	both := &lockedWriter{w: &all}
	cmd.Stdout, cmd.Stderr = io.MultiWriter(&answer, both), both
	err := cmd.Run()
	out := answer.Bytes()
	if err != nil {
		out = all.Bytes()
		msg := strings.TrimSpace(string(out))
		if len(msg) > 400 {
			msg = msg[:400]
		}
		return string(out), fmt.Errorf("%s %s: %v: %s", name, strings.Join(args, " "), err, msg)
	}
	return string(out), nil
}

// lockedWriter: the two outputs of a command come from two goroutines.
type lockedWriter struct {
	mu sync.Mutex
	w  io.Writer
}

func (l *lockedWriter) Write(b []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.w.Write(b)
}

// Paths of the files the helper reads and writes.
type Paths struct {
	Passwd, Group string
	SambaConf     string
	Settings      string
	Import        string
	Media, Users  string
	TimeMachine   string
	RootKeys      string // /root/.ssh/authorized_keys
	HomeGlobKeys  string // /var/home/*/.ssh/authorized_keys
	SSHUnit       string
	UPS           string // ups.SettingsPath
	Hostname      string
	Install       string // install.json of the installer
	Notify        string // notify.SettingsPath
	NotifySent    string // notify.SentPath
	Disks         string // disks.File
	DiskLinks     string // disks.Dir, "" for the real one (tests)
	// Lock serialises every change to users across the helper processes
	// (one per connection): the last-administrator check and the change
	// happen under it.
	Lock string
	// UIDHigh records the highest UID ever given to a NAS user, so a new
	// user never gets the UID (and the old files) of a deleted one.
	UIDHigh string
	// LibraryMove is the state of a library on its way to another pool.
	LibraryMove string
	// Proc is /proc (tests): smbd processes are recognised by their comm.
	Proc string
}

// DefaultPaths are the paths in the image.
var DefaultPaths = Paths{
	Passwd:       "/etc/passwd",
	Group:        "/etc/group",
	SambaConf:    samba.ConfPath,
	Settings:     samba.SettingsPath,
	Import:       samba.ImportPath,
	Media:        samba.MediaDir,
	Users:        samba.UsersDir,
	TimeMachine:  samba.TimeMachDir,
	RootKeys:     "/root/.ssh/authorized_keys",
	HomeGlobKeys: "/var/home/*/.ssh/authorized_keys",
	SSHUnit:      "sshd.service",
	UPS:          ups.SettingsPath,
	Hostname:     "/etc/hostname",
	Install:      "/var/lib/alpha/install.json",
	Notify:       notify.SettingsPath,
	NotifySent:   notify.SentPath,
	Disks:        disks.File,
	Lock:         "/run/alpha-admin/users.lock",
	UIDHigh:      "/var/lib/alpha/uid-high",
	LibraryMove:  "/var/lib/alpha/library-move.json",
	Proc:         "/proc",
}

// maxKeysFile caps how much of an authorized_keys file is read.
const maxKeysFile = 1 << 20

// Helper executes requests.
type Helper struct {
	Auth        authhelper.Authenticator
	Run         Runner
	Paths       Paths
	AdminGroups []string
	// KeepHomes: somebody deleted leaves the home folder behind, for the
	// administrators: on Desktop it has the documents of a person (DIST-062).
	KeepHomes bool
	MinUID    int
	// RootUID owns /root/.ssh/authorized_keys (0; tests use their own).
	RootUID int
	Now     func() time.Time
	Log     *slog.Logger
	// Storage: where pools are built (DIST-015).
	Storage storage.Paths
	// Archive: where media archives are (DIST-023); zero: DefaultPaths.
	Archive archive.Paths
	// Only: the operations this process may do (nil: all but Refuse);
	// Refuse: operations it never does. The users helper runs sandboxed
	// without disks; pools have their own helper unit (DIST-015).
	Only, Refuse []string
	// Snapshots, Backups: nil for the real system (DIST-027).
	Snapshots *snapshots.Manager
	Backups   *backup.Manager
	// Out: how notices leave the machine (tests).
	Out notify.Out
	// DiskNotices: nil for the real ones (DIST-070).
	DiskNotices *snapshots.Notices
	// AppManager: nil for the real system (DIST-050).
	AppManager *apps.Manager
	// Tasks: the history of what was done (nil: of the system, DIST-066).
	Tasks *tasks.Store
	// Usage and Chown: nil for the real ones (tests).
	Usage func(dir string) (size, free uint64, mounted bool)
	Chown func(path string, uid, gid int) error
}

// New returns a helper for the real system.
func New(a authhelper.Authenticator, log *slog.Logger) *Helper {
	return &Helper{Auth: a, Run: ExecRunner{}, Paths: DefaultPaths,
		AdminGroups: []string{"wheel", "alpha-admin"}, MinUID: 1000, Log: log,
		Storage: storage.DefaultPaths}
}

func (h *Helper) now() time.Time {
	if h.Now != nil {
		return h.Now()
	}
	return time.Now()
}

func (h *Helper) log() *slog.Logger {
	if h.Log != nil {
		return h.Log
	}
	return slog.New(slog.NewTextHandler(io.Discard, nil))
}

// opError is an error with a response code.
type opError struct{ code, msg string }

func (e *opError) Error() string { return e.code + ": " + e.msg }

func fail(code, format string, args ...any) error {
	return &opError{code: code, msg: fmt.Sprintf(format, args...)}
}

// Serve answers one request on rw.
func (h *Helper) Serve(ctx context.Context, rw io.ReadWriter) error {
	resp := h.handleLine(ctx, rw)
	b, err := json.Marshal(resp)
	if err != nil {
		return err
	}
	_, err = rw.Write(append(b, '\n'))
	return err
}

func (h *Helper) handleLine(ctx context.Context, r io.Reader) Response {
	line, err := bufio.NewReaderSize(io.LimitReader(r, maxLine), maxLine).ReadBytes('\n')
	if err != nil && !(errors.Is(err, io.EOF) && len(line) > 0) {
		return Response{Error: CodeBadRequest, Message: "no request"}
	}
	var req Request
	dec := json.NewDecoder(strings.NewReader(string(line)))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		return Response{Error: CodeBadRequest, Message: "bad request"}
	}
	resp, err := h.Handle(ctx, req)
	if err != nil {
		var oe *opError
		if errors.As(err, &oe) {
			return Response{Error: oe.code, Message: oe.msg}
		}
		h.log().Error("request failed", "op", req.Op, "err", err)
		return Response{Error: CodeFailed, Message: err.Error()}
	}
	resp.OK = true
	return resp
}

// Handle executes one request.
func (h *Helper) Handle(ctx context.Context, req Request) (Response, error) {
	if slices.Contains(h.Refuse, req.Op) || (h.Only != nil && !slices.Contains(h.Only, req.Op)) {
		return Response{}, fail(CodeBadRequest, "operation %q is not done by this helper", req.Op)
	}
	if needPassword(req) {
		if err := h.verifyAdmin(req); err != nil {
			return Response{}, err
		}
	}
	switch {
	case slices.Contains(SnapshotOps, req.Op):
		return h.snapshotOp(ctx, req)
	case slices.Contains(BackupOps, req.Op):
		return h.backupOp(ctx, req)
	case slices.Contains(AppOps, req.Op):
		return h.appOp(ctx, req)
	}
	switch req.Op {
	case OpUsers:
		users, err := h.users(ctx)
		return Response{Users: users}, err
	case OpUserCreate:
		return Response{}, h.locked(func() error { return h.createUser(ctx, req) })
	case OpUserPassword:
		return Response{}, h.locked(func() error { return h.setPassword(ctx, req) })
	case OpUserAdmin:
		return Response{}, h.locked(func() error { return h.setAdmin(ctx, req) })
	case OpUserDelete:
		return Response{}, h.locked(func() error { return h.deleteUser(ctx, req) })
	case OpSambaSync:
		return Response{}, h.locked(func() error { return h.sambaSync(ctx, req) })
	case OpSharingGet:
		s, err := samba.LoadSettings(h.Paths.Settings)
		return Response{Settings: &s, FolderStates: h.folderStates(s)}, err
	case OpFolderCreate, OpFolderSet, OpFolderMove, OpFolderDelete:
		return h.folderOp(ctx, req)
	case OpFilmsFolder:
		return h.filmsFolder(ctx, req)
	case OpLibraryMove, OpLibraryMoveStart, OpLibraryMoveSwitched, OpLibraryMoveStop:
		return h.libraryOp(ctx, req)
	case OpSharingSet:
		if req.Settings == nil {
			return Response{}, fail(CodeBadRequest, "settings missing")
		}
		var s samba.Settings
		err := h.locked(func() (err error) { s, err = h.setSharing(ctx, *req.Settings); return err })
		return Response{Settings: &s, FolderStates: h.folderStates(s)}, err
	case OpSSHGet:
		st, err := h.ssh(ctx)
		return Response{SSH: &st}, err
	case OpSSHKeyAdd, OpSSHKeyRemove:
		return h.sshKeyOp(ctx, req)
	case OpUserFolders:
		return h.userFolders(ctx, req)
	case OpUserSMB, OpUserSMBEnd:
		return h.smbOp(ctx, req)
	case OpUPSSet:
		if req.UPS == nil {
			return Response{}, fail(CodeBadRequest, "ups is required")
		}
		if err := req.UPS.Validate(); err != nil {
			return Response{}, fail(CodeBadRequest, "%v", err)
		}
		if err := ups.SaveSettings(h.Paths.UPS, *req.UPS); err != nil {
			return Response{}, err
		}
		return Response{}, nil
	case OpMachine, OpMachineSet:
		var m Machine
		err := h.locked(func() (err error) {
			if req.Op == OpMachineSet {
				if req.Machine == nil {
					return fail(CodeBadRequest, "machine missing")
				}
				if err := h.setMachine(ctx, *req.Machine); err != nil {
					return err
				}
			}
			m, err = h.machine(ctx)
			return err
		})
		return Response{Machine: &m}, err
	case OpSSHSet:
		if req.Enabled == nil {
			return Response{}, fail(CodeBadRequest, "enabled missing")
		}
		if err := h.setSSH(ctx, *req.Enabled); err != nil {
			return Response{}, err
		}
		st, err := h.ssh(ctx)
		return Response{SSH: &st}, err
	case OpPoolCreate:
		if h.isArchive(req.Pool) {
			return Response{}, fail(CodeConflict, "name_taken")
		}
		var plan storage.Plan
		var key string
		err := h.storageLocked(func() (err error) { plan, key, err = h.createPool(ctx, req); return err })
		if err != nil {
			return Response{}, err
		}
		return Response{Plan: &plan, RecoveryKey: key}, nil
	case OpPoolStatus:
		return Response{Health: h.poolHealth(ctx), CanEncrypt: h.Storage.CanEncrypt()}, nil
	case OpPoolReplace:
		if err := h.storageLocked(func() error { return h.replaceDisk(ctx, req) }); err != nil {
			return Response{}, err
		}
		return Response{Health: h.poolHealth(ctx)}, nil
	default:
		if req.Op == OpNetProbe {
			return Response{NetProbe: probeInternet(ctx, probeAddresses)}, nil
		}
		if slices.Contains(NotifyOps, req.Op) {
			return h.notifyOp(ctx, req)
		}
		if slices.Contains(diskOps, req.Op) {
			return h.diskOp(ctx, req)
		}
		if slices.Contains(poolOps, req.Op) {
			return h.poolOp(ctx, req)
		}
		if slices.Contains(archiveOps, req.Op) {
			return h.archiveOp(ctx, req)
		}
		return Response{}, fail(CodeBadRequest, "unknown operation %q", req.Op)
	}
}

// locked runs f holding the exclusive users lock (flock), so read, check
// and change of users never interleave between helper processes.
func (h *Helper) locked(f func() error) error {
	if h.Paths.Lock == "" {
		return f()
	}
	if err := os.MkdirAll(filepath.Dir(h.Paths.Lock), 0o755); err != nil {
		return err
	}
	lf, err := os.OpenFile(h.Paths.Lock, os.O_RDWR|os.O_CREATE|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return err
	}
	defer lf.Close()
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	defer syscall.Flock(int(lf.Fd()), syscall.LOCK_UN) //nolint:errcheck // closed right after
	return f()
}

// nextUID is one above both the highest human UID in passwd and the highest
// UID ever recorded in UIDHigh.
func (h *Helper) nextUID() (int, error) {
	high := h.MinUID - 1
	if b, err := os.ReadFile(h.Paths.UIDHigh); err == nil {
		if n, err := strconv.Atoi(strings.TrimSpace(string(b))); err == nil && n > high {
			high = n
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return 0, err
	}
	accts, _, err := h.humans()
	if err != nil {
		return 0, err
	}
	for _, a := range accts {
		high = max(high, a.uid)
	}
	if high+1 >= 60000 {
		return 0, fail(CodeConflict, "no free user ids left")
	}
	return high + 1, nil
}

func (h *Helper) recordUID(uid int) error {
	return samba.WriteAtomic(h.Paths.UIDHigh, []byte(strconv.Itoa(uid)+"\n"), 0o644)
}

// killSessions ends the user's SMB sessions: the smbd processes that serve
// them (one per client connection), found with smbstatus and checked by
// their comm, so an old tree connect cannot outlive a deleted account or an
// old password.
func (h *Helper) killSessions(ctx context.Context, user string) {
	out, err := h.Run.Run(ctx, "", "smbstatus", "--brief", "--json")
	if err != nil {
		h.log().Warn("smbstatus (smbd not running?)", "err", err)
		return
	}
	for _, pid := range sessionPIDs(out, user) {
		comm, err := os.ReadFile(filepath.Join(h.Paths.Proc, strconv.Itoa(pid), "comm"))
		if err != nil || !strings.HasPrefix(strings.TrimSpace(string(comm)), "smbd") {
			continue
		}
		if _, err := h.Run.Run(ctx, "", "kill", "-s", "TERM", "--", strconv.Itoa(pid)); err != nil {
			h.log().Warn("ending an SMB session", "user", user, "pid", pid, "err", err)
		} else {
			h.log().Info("SMB session ended", "user", user, "pid", pid)
		}
	}
}

// sessionPIDs reads `smbstatus --brief --json`: the server pids of the
// sessions of user.
func sessionPIDs(out, user string) []int {
	var st struct {
		Sessions map[string]struct {
			Username string `json:"username"`
			ServerID struct {
				PID json.RawMessage `json:"pid"`
			} `json:"server_id"`
		} `json:"sessions"`
	}
	if err := json.Unmarshal([]byte(out), &st); err != nil {
		slog.Warn("smbstatus: no answer that can be read, old connections go on", "err", err)
		return nil
	}
	var pids []int
	for _, s := range st.Sessions {
		name := s.Username
		if _, after, ok := strings.Cut(name, "\\"); ok {
			name = after
		}
		if !strings.EqualFold(name, user) {
			continue
		}
		raw := strings.Trim(string(s.ServerID.PID), `"`)
		if pid, err := strconv.Atoi(raw); err == nil && pid > 1 && !slices.Contains(pids, pid) {
			pids = append(pids, pid)
		}
	}
	slices.Sort(pids)
	return pids
}

// --- accounts database -----------------------------------------------------------------

type account struct {
	name, fullName, home string
	uid                  int
}

func readColon(path string) ([][]string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var out [][]string
	for _, l := range strings.Split(string(b), "\n") {
		if l == "" || strings.HasPrefix(l, "#") {
			continue
		}
		out = append(out, strings.Split(l, ":"))
	}
	return out, nil
}

// humans returns accounts with MinUID <= uid < 60000, and the members of
// each group.
func (h *Helper) humans() ([]account, map[string][]string, error) {
	pw, err := readColon(h.Paths.Passwd)
	if err != nil {
		return nil, nil, err
	}
	var accts []account
	for _, r := range pw {
		if len(r) < 6 {
			continue
		}
		uid, err := strconv.Atoi(r[2])
		if err != nil || uid < h.MinUID || uid >= 60000 {
			continue
		}
		full, _, _ := strings.Cut(r[4], ",")
		accts = append(accts, account{name: r[0], fullName: full, uid: uid, home: r[5]})
	}
	gr, err := readColon(h.Paths.Group)
	if err != nil {
		return nil, nil, err
	}
	members := map[string][]string{}
	for _, r := range gr {
		if len(r) < 4 || r[3] == "" {
			continue
		}
		members[r[0]] = strings.Split(r[3], ",")
	}
	return accts, members, nil
}

func inAny(members map[string][]string, groups []string, name string) bool {
	for _, g := range groups {
		if slices.Contains(members[g], name) {
			return true
		}
	}
	return false
}

// existsName reports whether name is taken by any user or group.
func (h *Helper) existsName(name string) (bool, error) {
	for _, f := range []string{h.Paths.Passwd, h.Paths.Group} {
		recs, err := readColon(f)
		if err != nil {
			return false, err
		}
		for _, r := range recs {
			if r[0] == name {
				return true, nil
			}
		}
	}
	return false, nil
}

func (h *Helper) sambaUsers(ctx context.Context) (map[string]bool, error) {
	out, err := h.Run.Run(ctx, "", "pdbedit", "-L")
	if err != nil {
		return nil, err
	}
	m := map[string]bool{}
	for _, l := range strings.Split(out, "\n") {
		if name, _, ok := strings.Cut(l, ":"); ok && authhelper.ValidUserName(name) {
			m[name] = true
		}
	}
	return m, nil
}

func (h *Helper) users(ctx context.Context) ([]User, error) {
	accts, members, err := h.humans()
	if err != nil {
		return nil, err
	}
	sam, err := h.sambaUsers(ctx)
	if err != nil {
		h.log().Warn("pdbedit -L", "err", err)
		sam = map[string]bool{}
	}
	users := make([]User, 0, len(accts))
	for _, a := range accts {
		users = append(users, User{
			Name: a.name, FullName: a.fullName, UID: a.uid,
			Admin: inAny(members, h.AdminGroups, a.name),
			NAS:   inAny(members, samba.NASGroups, a.name),
			Samba: sam[a.name],
		})
	}
	return users, nil
}

func (h *Helper) human(name string) (account, map[string][]string, []account, error) {
	accts, members, err := h.humans()
	if err != nil {
		return account{}, nil, nil, err
	}
	i := slices.IndexFunc(accts, func(a account) bool { return a.name == name })
	if i < 0 {
		return account{}, nil, nil, fail(CodeNotFound, "no such user %q", name)
	}
	return accts[i], members, accts, nil
}

// --- checks ----------------------------------------------------------------------------

// verifyAdmin checks the acting administrator's password with PAM.
func (h *Helper) verifyAdmin(req Request) error {
	if !authhelper.ValidUserName(req.Actor) || req.ActorPassword == "" || len(req.ActorPassword) > MaxPassword {
		return fail(CodeDenied, "administrator password required")
	}
	id, err := h.Auth.Authenticate(req.Actor, req.ActorPassword)
	if err != nil || id.UID < h.MinUID || id.User != req.Actor {
		return fail(CodeDenied, "wrong administrator password")
	}
	if !slices.ContainsFunc(id.Groups, func(g string) bool { return slices.Contains(h.AdminGroups, g) }) {
		return fail(CodeDenied, "not an administrator")
	}
	return nil
}

// storageLocked runs f holding the storage lock: one change to disks at a
// time across the helper processes.
func (h *Helper) storageLocked(f func() error) error {
	dir := h.Storage.Work
	if dir == "" {
		dir = storage.DefaultPaths.Work
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	lf, err := os.OpenFile(filepath.Join(dir, "storage.lock"), os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return err
	}
	defer lf.Close()
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	return f()
}

// poolHealth is the health of every pool.
func (h *Helper) poolHealth(ctx context.Context) map[string]storage.Health {
	out := map[string]storage.Health{}
	for _, p := range storage.List(h.Storage) {
		out[p.Name] = storage.Physical(storage.Status(ctx, h.Run, h.Storage, p.Name, nil))
	}
	return out
}

// replaceDisk: the administrator's password, the new disk checked as root,
// then `mdadm --add` or `btrfs replace` (DIST-017).
func (h *Helper) replaceDisk(ctx context.Context, req Request) error {
	if err := h.verifyAdmin(req); err != nil {
		return err
	}
	if err := storage.ValidName(req.Pool); err != nil {
		return fail(CodeBadRequest, "%v", err)
	}
	if len(req.Disks) != 1 {
		return fail(CodeBadRequest, "one new disk expected")
	}
	known := false
	for _, p := range storage.List(h.Storage) {
		known = known || p.Name == req.Pool
	}
	if !known {
		return fail(CodeNotFound, "no pool %q", req.Pool)
	}
	disks, err := h.freeDisks(ctx, req)
	if err != nil {
		return err
	}
	h.log().Info("replacing a disk", "pool", req.Pool, "disk", disks[0].Path, "actor", req.Actor)
	c := &storage.Creator{Run: h.Run, Paths: h.Storage}
	if err := c.Replace(ctx, req.Pool, disks[0]); err != nil {
		h.log().Error("disk not replaced", "pool", req.Pool, "err", err)
		if errors.Is(err, storage.ErrPoolFull) {
			return fail(CodePoolFull, "%v", err)
		}
		if refused := (*storage.RefusedError)(nil); errors.As(err, &refused) {
			return fail(CodeConflict, "%s", refused.Code)
		}
		return fail(CodeFailed, "%v", err)
	}
	return nil
}

// createPool: the administrator's password, then the disks checked again
// here as root (never trusting the daemon's list), then the pool.
func (h *Helper) createPool(ctx context.Context, req Request) (_ storage.Plan, key string, _ error) {
	if err := h.verifyAdmin(req); err != nil {
		return storage.Plan{}, "", err
	}
	if err := storage.ValidName(req.Pool); err != nil {
		return storage.Plan{}, "", fail(CodeBadRequest, "%v", err)
	}
	disks, err := h.freeDisks(ctx, req)
	if err != nil {
		return storage.Plan{}, "", err
	}
	sizes := make([]uint64, len(disks))
	for i, d := range disks {
		sizes[i] = d.Size
	}
	if _, err := storage.Compute(req.Goal, sizes); err != nil {
		return storage.Plan{}, "", fail(CodeBadRequest, "%v", err)
	}
	h.log().Info("creating a pool", "pool", req.Pool, "goal", req.Goal, "encrypted", req.Encrypt, "disks", req.Disks, "actor", req.Actor)
	c := &storage.Creator{Run: h.Run, Paths: h.Storage, Chown: os.Lchown, Encrypt: req.Encrypt}
	plan, err := c.Create(ctx, req.Pool, req.Goal, disks)
	if err != nil {
		h.log().Error("pool not created", "pool", req.Pool, "err", err)
		if refused := (*storage.RefusedError)(nil); errors.As(err, &refused) {
			return storage.Plan{}, "", fail(CodeConflict, "%s", refused.Code)
		}
		return storage.Plan{}, "", fail(CodeFailed, "%v", err)
	}
	// Versions from the first day; trouble here is no reason to fail the pool:
	// the hourly run tries again.
	if err := h.SnapshotManager(ctx).Ensure(ctx, req.Pool); err != nil {
		h.log().Error("folders of snapshots", "pool", req.Pool, "err", err)
	}
	h.log().Info("pool created", "pool", req.Pool, "layout", plan.Layout.Describe(), "capacity", plan.Capacity)
	return plan, c.Key, nil
}

// CheckPassword validates a new password: length and no control characters
// (chpasswd and smbpasswd read lines).
func CheckPassword(pw string) error {
	if utf8.RuneCountInString(pw) < MinPassword {
		return fail(CodeBadRequest, "the password must be at least %d characters", MinPassword)
	}
	if len(pw) > MaxPassword || !utf8.ValidString(pw) {
		return fail(CodeBadRequest, "the password is too long or not UTF-8")
	}
	for _, r := range pw {
		if unicode.IsControl(r) {
			return fail(CodeBadRequest, "the password must not contain control characters")
		}
	}
	return nil
}

func checkFullName(s string) error {
	if utf8.RuneCountInString(s) > maxFullName || !utf8.ValidString(s) {
		return fail(CodeBadRequest, "the full name is too long")
	}
	for _, r := range s {
		if unicode.IsControl(r) || r == ':' || r == ',' {
			return fail(CodeBadRequest, "the full name must not contain ':' ',' or control characters")
		}
	}
	return nil
}

// reserved names cannot be created even if free.
var reserved = []string{"root", "admin", "administrator", "guest", "nobody", "alpha-admin", "alpha-users", "kinolune", "wheel", "users"}

// --- operations ------------------------------------------------------------------------

func (h *Helper) createUser(ctx context.Context, req Request) error {
	if err := h.verifyAdmin(req); err != nil {
		return err
	}
	if !authhelper.ValidUserName(req.User) || slices.Contains(reserved, req.User) || strings.HasPrefix(req.User, "alpha-") {
		return fail(CodeBadRequest, "invalid user name %q: lower-case latin letters, digits, '-' and '_'", req.User)
	}
	if err := checkFullName(req.FullName); err != nil {
		return err
	}
	if err := CheckPassword(req.Password); err != nil {
		return err
	}
	taken, err := h.existsName(req.User)
	if err != nil {
		return err
	}
	if taken {
		return fail(CodeConflict, "the name %q is taken", req.User)
	}
	// Before the account is made: a mistake must not leave half of it.
	settings, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		return err
	}
	if err := checkAccess(settings, req.Access); err != nil {
		return err
	}
	groups := samba.UsersGroup
	if req.Admin != nil && *req.Admin {
		groups += ",wheel"
	}
	uid, err := h.nextUID()
	if err != nil {
		return err
	}
	if _, err := h.Run.Run(ctx, "", "useradd", "-m", "-U", "-u", strconv.Itoa(uid), "-s", "/bin/bash", "-G", groups, "-c", req.FullName, "--", req.User); err != nil {
		return err
	}
	if err := h.recordUID(uid); err != nil {
		return err
	}
	if err := h.setPasswords(ctx, req.User, req.Password); err != nil {
		return err
	}
	h.log().Info("user created", "user", req.User, "by", req.Actor, "admin", req.Admin != nil && *req.Admin)
	if err := h.ensureDirs(ctx, req.User); err != nil {
		return err
	}
	return h.setAccess(ctx, req.User, req.Access)
}

// setPasswords sets the OS and the Samba password.
func (h *Helper) setPasswords(ctx context.Context, user, pw string) error {
	if _, err := h.Run.Run(ctx, user+":"+pw+"\n", "chpasswd"); err != nil {
		return err
	}
	return h.setSamba(ctx, user, pw)
}

func (h *Helper) setSamba(ctx context.Context, user, pw string) error {
	_, err := h.Run.Run(ctx, pw+"\n"+pw+"\n", "smbpasswd", "-a", "-s", "--", user)
	return err
}

func (h *Helper) setPassword(ctx context.Context, req Request) error {
	if err := h.verifyAdmin(req); err != nil {
		return err
	}
	if err := CheckPassword(req.Password); err != nil {
		return err
	}
	if _, _, _, err := h.human(req.User); err != nil {
		return err
	}
	if err := h.setPasswords(ctx, req.User, req.Password); err != nil {
		return err
	}
	// Connections opened with the old password end.
	h.killSessions(ctx, req.User)
	h.log().Info("password changed", "user", req.User, "by", req.Actor)
	return h.ensureDirs(ctx, req.User)
}

func (h *Helper) adminCount(members map[string][]string, accts []account) int {
	n := 0
	for _, a := range accts {
		if inAny(members, h.AdminGroups, a.name) {
			n++
		}
	}
	return n
}

func (h *Helper) setAdmin(ctx context.Context, req Request) error {
	if req.Admin == nil {
		return fail(CodeBadRequest, "admin missing")
	}
	if err := h.verifyAdmin(req); err != nil {
		return err
	}
	_, members, accts, err := h.human(req.User)
	if err != nil {
		return err
	}
	isAdmin := inAny(members, h.AdminGroups, req.User)
	if *req.Admin == isAdmin {
		return nil
	}
	if *req.Admin {
		_, err := h.Run.Run(ctx, "", "usermod", "-a", "-G", "wheel,"+samba.UsersGroup, "--", req.User)
		h.log().Info("administrator added", "user", req.User, "by", req.Actor)
		return err
	}
	if req.User == req.Actor {
		return fail(CodeConflict, "you cannot remove your own administrator rights")
	}
	if h.adminCount(members, accts) <= 1 {
		return fail(CodeConflict, "%s is the last administrator", req.User)
	}
	// Stays a NAS user.
	if !slices.Contains(members[samba.UsersGroup], req.User) {
		if _, err := h.Run.Run(ctx, "", "usermod", "-a", "-G", samba.UsersGroup, "--", req.User); err != nil {
			return err
		}
	}
	for _, g := range h.AdminGroups {
		if slices.Contains(members[g], req.User) {
			if _, err := h.Run.Run(ctx, "", "gpasswd", "-d", req.User, g); err != nil {
				return err
			}
		}
	}
	h.log().Info("administrator removed", "user", req.User, "by", req.Actor)
	return nil
}

func (h *Helper) deleteUser(ctx context.Context, req Request) error {
	if err := h.verifyAdmin(req); err != nil {
		return err
	}
	gone, members, accts, err := h.human(req.User)
	if err != nil {
		return err
	}
	if req.User == req.Actor {
		return fail(CodeConflict, "you cannot delete yourself")
	}
	if inAny(members, h.AdminGroups, req.User) && h.adminCount(members, accts) <= 1 {
		return fail(CodeConflict, "%s is the last administrator", req.User)
	}
	if _, err := h.Run.Run(ctx, "", "pdbedit", "-x", "-u", req.User); err != nil {
		h.log().Info("no Samba account to delete", "user", req.User)
	}
	h.killSessions(ctx, req.User)
	if err := h.forgetUser(ctx, req.User); err != nil {
		return err
	}
	// Keep the UID used, even if passwd held the highest one only.
	if a, _, _, err := h.human(req.User); err == nil {
		if high, err := h.nextUID(); err == nil && a.uid >= high-1 {
			if err := h.recordUID(a.uid); err != nil {
				return err
			}
		}
	}
	// Files in the shares are kept, out of reach of a future user with the
	// same UID: renamed and handed to root:wheel for the administrators.
	stamp := h.now().UTC().Format("20060102-150405")
	kept := []string{filepath.Join(h.Paths.Users, req.User), filepath.Join(h.Paths.TimeMachine, req.User)}
	remove := []string{"-r", "--", req.User}
	if h.KeepHomes {
		remove = remove[1:]
		if filepath.Base(gone.home) == req.User {
			kept = append(kept, filepath.Clean(gone.home))
		}
	}
	for _, p := range kept {
		dir := filepath.Dir(p)
		if _, err := os.Lstat(p); err != nil {
			continue
		}
		dst := filepath.Join(dir, "deleted-"+req.User+"-"+stamp)
		if _, err := h.Run.Run(ctx, "", "mv", "-T", "--", p, dst); err != nil {
			return err
		}
		if _, err := h.Run.Run(ctx, "", "chown", "-R", "--no-dereference", "root:wheel", "--", dst); err != nil {
			return err
		}
		if _, err := h.Run.Run(ctx, "", "chmod", "-R", "u+rwX,g+rwX,o-rwx", "--", dst); err != nil {
			return err
		}
	}
	h.keepTrash(req.User, "deleted-"+req.User+"-"+stamp)
	if _, err := h.Run.Run(ctx, "", "userdel", remove...); err != nil {
		return err
	}
	h.log().Info("user deleted", "user", req.User, "by", req.Actor)
	return nil
}

// sambaSync sets the Samba password of a NAS user after the helper checked
// it with PAM itself (called after every successful admin log-in).
func (h *Helper) sambaSync(ctx context.Context, req Request) error {
	if !authhelper.ValidUserName(req.User) || req.Password == "" || len(req.Password) > MaxPassword {
		return fail(CodeDenied, "denied")
	}
	id, err := h.Auth.Authenticate(req.User, req.Password)
	if err != nil || id.UID < h.MinUID || id.User != req.User {
		return fail(CodeDenied, "denied")
	}
	nas := append([]string{}, samba.NASGroups...)
	if !slices.ContainsFunc(id.Groups, func(g string) bool { return slices.Contains(nas, g) }) {
		return nil // not a NAS user: no shares
	}
	if strings.ContainsFunc(req.Password, unicode.IsControl) {
		return fail(CodeBadRequest, "password with control characters")
	}
	if err := h.setSamba(ctx, req.User, req.Password); err != nil {
		return err
	}
	return h.ensureDirs(ctx, req.User)
}

// ensureDirs creates the user's folders in Users and TimeMachine.
func (h *Helper) ensureDirs(ctx context.Context, user string) error {
	for _, dir := range []string{h.Paths.Users, h.Paths.TimeMachine} {
		if _, err := h.Run.Run(ctx, "", "install", "-d", "-m", "0700", "-o", user, "-g", user, "--", filepath.Join(dir, user)); err != nil {
			return err
		}
	}
	return nil
}

func (h *Helper) setSharing(ctx context.Context, s samba.Settings) (samba.Settings, error) {
	old, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		return old, err
	}
	// The folders have operations of their own, with their own checks.
	s.Folders = old.Folders
	if err := h.applySharing(ctx, old, s); err != nil {
		return old, err
	}
	h.log().Info("sharing settings changed", "media_guest_read", s.MediaGuestRead, "time_machine", s.TimeMachine())
	return s, nil
}

// applySharing writes s and what it renders, and goes back to old when Samba
// refuses it.
func (h *Helper) applySharing(ctx context.Context, old, s samba.Settings) error {
	oldConf, oldErr := os.ReadFile(h.Paths.SambaConf)
	if err := samba.SaveSettings(h.Paths.Settings, s); err != nil {
		return err
	}
	err := samba.WriteAtomic(h.Paths.SambaConf, []byte(h.sambaConf(ctx, s)), 0o644)
	if err == nil {
		_, err = h.Run.Run(ctx, "", "testparm", "-s", "--suppress-prompt")
	}
	if err != nil {
		// Roll back: never leave smbd with a configuration it refuses.
		_ = samba.SaveSettings(h.Paths.Settings, old)
		if oldErr == nil {
			_ = samba.WriteAtomic(h.Paths.SambaConf, oldConf, 0o644)
		}
		return err
	}
	h.reloadSamba(ctx)
	return nil
}

func (h *Helper) reloadSamba(ctx context.Context) {
	if _, err := h.Run.Run(ctx, "", "smbcontrol", "smbd", "reload-config"); err != nil {
		h.log().Warn("smbd reload (not running?)", "err", err)
	}
}

// RenderBoot is `alpha-admin-priv render-samba`: run as root before smbd at
// every boot. It renders the configuration from the settings, imports the
// installer's Samba password, and creates the folders of every NAS user.
func (h *Helper) RenderBoot(ctx context.Context) error {
	s, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		h.log().Error("settings unreadable, using the defaults", "err", err)
		s = samba.Settings{}
	}
	if err := samba.WriteAtomic(h.Paths.SambaConf, []byte(h.sambaConf(ctx, s)), 0o644); err != nil {
		return err
	}
	if _, err := os.Stat(h.Paths.Import); err == nil {
		// Kept on failure: the next boot tries again.
		if _, err := h.Run.Run(ctx, "", "pdbedit", "-i", "smbpasswd:"+h.Paths.Import, "-e", "tdbsam"); err != nil {
			h.log().Error("import of the installer's Samba password failed", "err", err)
		} else {
			h.log().Info("installer's Samba password imported")
			if err := os.Remove(h.Paths.Import); err != nil {
				return err
			}
		}
	}
	for _, f := range s.Folders {
		if f.Busy() { // a restart has cut it off
			if err := h.startMove(ctx, f.ID); err != nil {
				h.log().Error("a move does not go on", "folder", f.Name, "err", err)
			}
		}
	}
	h.tidyLibraryMove(ctx, nil)
	accts, members, err := h.humans()
	if err != nil {
		return err
	}
	for _, a := range accts {
		if inAny(members, samba.NASGroups, a.name) {
			if err := h.ensureDirs(ctx, a.name); err != nil {
				h.log().Warn("folders", "user", a.name, "err", err)
			}
		}
	}
	return nil
}

func (h *Helper) countKeys() int {
	n := h.keysIn(h.Paths.RootKeys, h.RootUID)
	homes, _ := filepath.Glob(h.Paths.HomeGlobKeys)
	for _, f := range homes {
		// <home>/.ssh/authorized_keys must belong to the owner of <home>.
		home := filepath.Dir(filepath.Dir(f))
		st, err := os.Lstat(home)
		if err != nil || !st.IsDir() {
			continue
		}
		if sys, ok := st.Sys().(*syscall.Stat_t); ok {
			n += h.keysIn(f, int(sys.Uid))
		}
	}
	return n
}

// keysIn counts the keys in one authorized_keys file, as root, safely: no
// symlinks (O_NOFOLLOW), no FIFOs or devices (O_NONBLOCK, regular files
// only), owned by owner, at most maxKeysFile bytes read.
func (h *Helper) keysIn(path string, owner int) int {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return 0
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !st.Mode().IsRegular() {
		return 0
	}
	if sys, ok := st.Sys().(*syscall.Stat_t); !ok || int(sys.Uid) != owner {
		return 0
	}
	b, err := io.ReadAll(io.LimitReader(f, maxKeysFile))
	if err != nil {
		return 0
	}
	n := 0
	for _, l := range strings.Split(string(b), "\n") {
		if l = strings.TrimSpace(l); l != "" && !strings.HasPrefix(l, "#") {
			n++
		}
	}
	return n
}

func (h *Helper) ssh(ctx context.Context) (SSHState, error) {
	st := SSHState{AuthorizedKeys: h.countKeys(), Keys: h.sshKeys()}
	out, _ := h.Run.Run(ctx, "", "systemctl", "is-enabled", h.Paths.SSHUnit)
	st.Enabled = strings.TrimSpace(out) == "enabled"
	out, _ = h.Run.Run(ctx, "", "systemctl", "is-active", h.Paths.SSHUnit)
	st.Active = strings.TrimSpace(out) == "active"
	return st, nil
}

func (h *Helper) setSSH(ctx context.Context, on bool) error {
	verb := "disable"
	if on {
		verb = "enable"
	}
	if _, err := h.Run.Run(ctx, "", "systemctl", verb, "--now", h.Paths.SSHUnit); err != nil {
		return err
	}
	h.log().Info("ssh", "enabled", on)
	return nil
}

// --- client ----------------------------------------------------------------------------

// Errors of the client, matching the codes.
var (
	ErrDenied      = errors.New("wrong administrator password")
	ErrBadRequest  = errors.New("bad request")
	ErrNotFound    = errors.New("not found")
	ErrConflict    = errors.New("conflict")
	ErrPlace       = errors.New("place")
	ErrPoolFull    = errors.New("pool full")
	ErrUnavailable = errors.New("privileged helper unavailable")
)

// Client asks the helper over its unix socket.
type Client struct {
	Socket  string
	Timeout time.Duration
}

// Do sends one request.
func (c *Client) Do(ctx context.Context, req Request) (Response, error) {
	timeout := c.Timeout
	if timeout <= 0 {
		timeout = 90 * time.Second
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	var d net.Dialer
	conn, err := d.DialContext(ctx, "unix", c.Socket)
	if err != nil {
		return Response{}, fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	defer conn.Close()
	if dl, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(dl)
	}
	b, _ := json.Marshal(req)
	if _, err := conn.Write(append(b, '\n')); err != nil {
		return Response{}, fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	line, err := bufio.NewReaderSize(io.LimitReader(conn, 8<<20), 64<<10).ReadBytes('\n')
	if err != nil && len(line) == 0 {
		return Response{}, fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	var resp Response
	if err := json.Unmarshal(line, &resp); err != nil {
		return Response{}, fmt.Errorf("%w: bad answer: %v", ErrUnavailable, err)
	}
	if !resp.OK {
		base := ErrUnavailable
		switch resp.Error {
		case CodeDenied:
			base = ErrDenied
		case CodeBadRequest:
			base = ErrBadRequest
		case CodeNotFound:
			base = ErrNotFound
		case CodeConflict:
			base = ErrConflict
		case CodePlace:
			base = ErrPlace
		case CodePoolFull:
			base = ErrPoolFull
		case CodeFailed:
			return resp, fmt.Errorf("system command failed: %s", resp.Message)
		}
		return resp, fmt.Errorf("%w: %s", base, resp.Message)
	}
	return resp, nil
}

// WatchUPS until ctx ends; without a UPS it returns at once.
func (h *Helper) WatchUPS(ctx context.Context) error {
	n := notices(ctx, h.log())
	return ups.New(h.log(), n.Raise, n.Resolve).Watch(ctx)
}
