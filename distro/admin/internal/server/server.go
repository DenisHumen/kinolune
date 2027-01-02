// SPDX-License-Identifier: MPL-2.0

// Package server is the HTTP API of alpha-admin: login and sessions, the
// REST layer over the system D-Bus services, and the proxy to alpha-updated.
// The API is described in openapi.yaml (served at /api/v1/openapi.yaml).
package server

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/files"
	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/metrics"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/updproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/webui"
)

//go:embed openapi.yaml
var openAPI []byte

// OpenAPI returns the embedded API description.
func OpenAPI() []byte { return openAPI }

// CookieName is the session cookie. The __Host- prefix makes browsers
// require Secure, Path=/ and no Domain, so no other host can plant it.
const CookieName = "__Host-alpha_admin"

// CSRFHeader carries the session's CSRF token on changing requests.
const CSRFHeader = "X-CSRF-Token"

// maxJSON bounds request bodies of our own endpoints.
const maxJSON = 64 << 10

// Verifier checks a password (authhelper.Client in production).
type Verifier interface {
	Verify(ctx context.Context, user, password string) (authhelper.Identity, error)
}

// Services is the systemd part (system.Systemd).
type Services interface {
	Units(ctx context.Context) ([]system.UnitStatus, error)
	Unit(ctx context.Context, name string) (system.UnitStatus, error)
	Restart(ctx context.Context, name string) (string, error)
	Journal(ctx context.Context, name string, n int) ([]system.JournalEntry, error)
	Kernel(ctx context.Context) ([]system.JournalEntry, error)
}

// Network is the NetworkManager part (system.NetworkManager).
type Network interface {
	Status(ctx context.Context) (system.NetworkStatus, error)
	Connections(ctx context.Context) ([]system.Connection, error)
	Up(ctx context.Context, uuid string) error
	Down(ctx context.Context, uuid string) error
	SetWireless(ctx context.Context, enabled bool) error
	// The address of the server (DIST-039): tried, then kept or taken back.
	CheckAddress(ctx context.Context, uuid string, want system.AddressSettings) error
	ChangeAddress(ctx context.Context, uuid string, want system.AddressSettings) (*system.AddressChange, error)
	KeepAddress(ctx context.Context) (*system.AddressChange, error)
	RevertAddress(ctx context.Context) (*system.AddressChange, error)
	AddressChange(ctx context.Context) *system.AddressChange
	// Wi-Fi and the way out (DIST-071).
	Wifi(ctx context.Context, scan bool) (system.WifiState, error)
	ConnectWifi(ctx context.Context, want system.WifiRequest) (*system.WifiTrial, error)
	KeepWifi(ctx context.Context) (*system.WifiTrial, error)
	RevertWifi(ctx context.Context) (*system.WifiTrial, error)
	ForgetWifi(ctx context.Context, uuid string) error
	CheckNetwork(ctx context.Context, probe system.Probe) (system.NetworkCheck, error)
}

// Firewall is the firewalld part (system.Firewalld).
type Firewall interface {
	Status(ctx context.Context) (system.FirewallStatus, error)
	SetOpening(ctx context.Context, name string, open bool) error
}

// Disks is the UDisks2 part (system.UDisks).
type Disks interface {
	List(ctx context.Context) (system.DiskReport, error)
	Mount(ctx context.Context, device string) (string, error)
	Unmount(ctx context.Context, device string) error
}

// Power is the logind part (system.Logind).
type Power interface {
	Inhibitors(ctx context.Context) ([]system.Inhibitor, error)
	Reboot(ctx context.Context) error
	PowerOff(ctx context.Context) error
}

// Info is static information about this machine.
type Info struct {
	// Edition is desktop.Edition, or empty on Server (DIST-062).
	Edition        string
	OSVersion      string
	TLSFingerprint string
	// Install is /var/lib/alpha/install.json (nil if absent).
	Install *InstallInfo
	// InstallPath: read it again each time.
	InstallPath string
	// ProcRoot is /proc (tests).
	ProcRoot string
	// Root is where the hardware is read from: "/", a folder in tests.
	Root string
	// Hostname returns the host name (Hostname if nil).
	Hostname func() (string, error)
}

// Server is the HTTP handler of alpha-admin.
type Server struct {
	Verifier    Verifier
	Sessions    *auth.Store
	Limiter     *auth.Limiter
	AdminGroups []string
	Services    Services
	Network     Network
	Firewall    Firewall
	Disks       Disks
	Power       Power
	Updates     *updproxy.Client
	// Media: the media server under this address and sign-in (DIST-048).
	Media *mediaproxy.Client
	// Accounts: users, Samba and SSH through the root helper (DIST-018).
	Accounts Accounts
	// UPSDir, UPSSettings: ups.RunDir and ups.SettingsPath if empty.
	UPSDir, UPSSettings string
	// Storage: pools through the storage helper (DIST-015).
	Storage Accounts
	// Backups: copies through the backup helper (DIST-027).
	Backups Accounts
	// Apps: containers through the apps helper (DIST-050).
	Apps Accounts
	// Files of people, by a helper that becomes each of them (DIST-049).
	Files files.Asker
	// Notices: disk failures, SMART, scrub, free space (DIST-016).
	Notices *notify.Store
	// Tasks: the history of what was done (DIST-066); nil: none is kept.
	Tasks *tasks.Store
	// DiskSettings: the numbers of the bays and the spare disks ("": disks.File).
	DiskSettings string
	// FirstSteps: the file of the first steps (DIST-052).
	FirstSteps string
	stepsMu    sync.Mutex
	filmsMu    sync.Mutex
	// Metrics: the last hour of load for the summary graphs (DIST-040).
	Metrics *metrics.Sampler
	// Load: the last day of it, by who takes it (DIST-074).
	Load *metrics.Load
	// Logins: who logged in, and wrong passwords (DIST-067).
	Logins auth.Logins
	// Known tells whether a name is an account here (nil: of the system).
	Known func(name string) bool
	// AdminNow re-checks on every request that the session's user still
	// exists and is an administrator (nil: no check, tests).
	AdminNow func(user string) bool
	Info     Info
	Log      *slog.Logger
	// ConfirmTTL is how long the confirmation of a reboot, a power-off, an
	// update or a rollback is valid.
	ConfirmTTL time.Duration
	Now        func() time.Time

	// archives: the connected media archives (nil: of this system, DIST-023).
	archives func() []archive.Archive
	// pools: of a test (nil: of this system).
	pools func() []storage.Pool

	// wake tells KeepLibraryMove that a library was sent on its way.
	wakeOnce sync.Once
	wake     chan struct{}

	once    sync.Once
	mux     *http.ServeMux
	mu      sync.Mutex
	confirm map[string]pendingAction
	names   map[string]string // of folders and copies by id, for the history
	// copies: the disks of the backups as last told, see takenLately.
	copies   []string
	copiesAt time.Time

	fileWork fileTasks
}

func (s *Server) now() time.Time {
	if s.Now != nil {
		return s.Now()
	}
	return time.Now()
}

func (s *Server) log() *slog.Logger {
	if s.Log != nil {
		return s.Log
	}
	return slog.New(slog.NewTextHandler(io.Discard, nil))
}

// ServeHTTP implements http.Handler.
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.once.Do(s.routes)
	h := w.Header()
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("X-Frame-Options", "DENY")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
	h.Set("Cross-Origin-Opener-Policy", "same-origin")
	h.Set("Cross-Origin-Resource-Policy", "same-origin")
	if strings.HasPrefix(r.URL.Path, "/api/") {
		h.Set("Cache-Control", "no-store")
	}
	s.mux.ServeHTTP(w, r)
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"service": "alpha-admin", "status": "ok", "os_version": s.Info.OSVersion})
}

type handler func(w http.ResponseWriter, r *http.Request, sess *auth.Session)

func (s *Server) routes() {
	m := http.NewServeMux()
	m.HandleFunc("GET /health", s.health)
	m.HandleFunc("GET /healthz", s.health)
	m.HandleFunc("GET /{$}", webui.Index)
	m.HandleFunc("GET "+webui.Prefix, webui.Static)
	m.HandleFunc("GET /static/fonts/inter.ttf", webui.Font)
	m.HandleFunc("GET /api/v1/info", s.info)
	m.HandleFunc("GET /api/v1/openapi.yaml", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/yaml; charset=utf-8")
		_, _ = w.Write(openAPI)
	})
	m.HandleFunc("POST /api/v1/session", s.login)
	m.HandleFunc("GET /api/v1/session", s.person(s.session))
	m.HandleFunc("DELETE /api/v1/session", s.person(s.logout))

	m.HandleFunc("GET /api/v1/system", s.admin(s.systemInfo))
	m.HandleFunc("GET /api/v1/system/history", s.admin(s.systemHistory))
	m.HandleFunc("GET /api/v1/system/load", s.admin(s.systemLoad))

	m.HandleFunc("GET /api/v1/services", s.admin(s.listServices))
	m.HandleFunc("GET /api/v1/services/{unit}", s.admin(s.getService))
	m.HandleFunc("POST /api/v1/services/{unit}/restart", s.admin(s.restartService))
	m.HandleFunc("GET /api/v1/services/{unit}/journal", s.admin(s.journal))

	m.HandleFunc("GET /api/v1/network", s.admin(s.networkStatus))
	m.HandleFunc("GET /api/v1/network/connections", s.admin(s.connections))
	m.HandleFunc("POST /api/v1/network/connections/{uuid}/up", s.admin(s.connectionUp))
	m.HandleFunc("POST /api/v1/network/connections/{uuid}/down", s.admin(s.connectionDown))
	m.HandleFunc("PUT /api/v1/network/wireless", s.admin(s.wireless))
	m.HandleFunc("PUT /api/v1/network/connections/{uuid}/address", s.admin(s.changeAddress))
	m.HandleFunc("POST /api/v1/network/address-change/confirm", s.admin(s.keepAddress))
	m.HandleFunc("DELETE /api/v1/network/address-change", s.admin(s.revertAddress))
	m.HandleFunc("GET /api/v1/network/wifi", s.admin(s.wifi))
	m.HandleFunc("POST /api/v1/network/wifi/scan", s.admin(s.scanWifi))
	m.HandleFunc("POST /api/v1/network/wifi/connect", s.admin(s.connectWifi))
	m.HandleFunc("POST /api/v1/network/wifi/trial/confirm", s.admin(s.keepWifi))
	m.HandleFunc("DELETE /api/v1/network/wifi/trial", s.admin(s.revertWifi))
	m.HandleFunc("DELETE /api/v1/network/wifi/saved/{uuid}", s.admin(s.forgetWifi))
	m.HandleFunc("POST /api/v1/network/check", s.admin(s.checkNetwork))

	m.HandleFunc("GET /api/v1/firewall", s.admin(s.firewallStatus))
	m.HandleFunc("PUT /api/v1/firewall/openings/{name}", s.admin(s.setOpening))

	m.HandleFunc("GET /api/v1/users", s.admin(s.listUsers))
	m.HandleFunc("POST /api/v1/users", s.admin(s.createUser))
	m.HandleFunc("PUT /api/v1/users/{name}/password", s.admin(s.setUserPassword))
	m.HandleFunc("PUT /api/v1/users/{name}/admin", s.admin(s.setUserAdmin))
	m.HandleFunc("DELETE /api/v1/users/{name}", s.admin(s.deleteUser))
	m.HandleFunc("PUT /api/v1/users/{name}/folders", s.admin(s.setUserFolders))
	m.HandleFunc("GET /api/v1/users/{name}/computers", s.admin(s.userComputers))
	m.HandleFunc("POST /api/v1/users/{name}/sign-out", s.admin(s.signOutUser))

	m.HandleFunc("GET /api/v1/sharing", s.admin(s.sharing))
	m.HandleFunc("PUT /api/v1/sharing", s.admin(s.setSharing))
	m.HandleFunc("GET /api/v1/library-move", s.admin(s.libraryMove))
	m.HandleFunc("POST /api/v1/library-move", s.admin(s.startLibraryMove))
	m.HandleFunc("DELETE /api/v1/library-move", s.admin(s.stopLibraryMove))
	m.HandleFunc("POST /api/v1/sharing/folders", s.admin(s.createFolder))
	m.HandleFunc("PUT /api/v1/sharing/folders/{id}", s.admin(s.setFolder))
	m.HandleFunc("POST /api/v1/sharing/folders/{id}/move", s.admin(s.moveFolder))
	m.HandleFunc("DELETE /api/v1/sharing/folders/{id}", s.admin(s.deleteFolder))

	m.HandleFunc("GET /api/v1/ssh", s.admin(s.sshStatus))
	m.HandleFunc("PUT /api/v1/ssh", s.admin(s.setSSH))
	m.HandleFunc("GET /api/v1/machine", s.admin(s.machine))
	m.HandleFunc("PUT /api/v1/machine", s.admin(s.setMachine))
	m.HandleFunc("GET /api/v1/settings-file", s.admin(s.settingsFile))
	m.HandleFunc("POST /api/v1/settings-file/restore", s.admin(s.restoreSettings))
	m.HandleFunc("GET /api/v1/support-file", s.admin(s.supportFile))
	m.HandleFunc("POST /api/v1/reset", s.admin(s.reset))
	m.HandleFunc("POST /api/v1/ssh/keys", s.admin(s.addSSHKey))
	m.HandleFunc("DELETE /api/v1/ssh/keys", s.admin(s.removeSSHKey))
	m.HandleFunc("GET /api/v1/sessions", s.person(s.listSessions))
	m.HandleFunc("DELETE /api/v1/sessions", s.person(s.endSessions))
	m.HandleFunc("DELETE /api/v1/sessions/{id}", s.person(s.endSession))
	m.HandleFunc("GET /api/v1/notify", s.admin(s.notifyState))
	m.HandleFunc("PUT /api/v1/notify", s.admin(s.setNotify))
	m.HandleFunc("POST /api/v1/notify/test", s.admin(s.testNotify))
	m.HandleFunc("GET /api/v1/ups", s.admin(s.upsStatus))
	m.HandleFunc("PUT /api/v1/ups", s.admin(s.setUPS))

	m.HandleFunc("GET /api/v1/disks", s.admin(s.disks))
	m.HandleFunc("POST /api/v1/disks/{device}/mount", s.admin(s.mount))
	m.HandleFunc("POST /api/v1/disks/{device}/unmount", s.admin(s.unmount))
	m.HandleFunc("PUT /api/v1/disks/bays", s.admin(s.diskBays))
	m.HandleFunc("POST /api/v1/disks/{device}/check", s.admin(s.diskDo(privhelper.OpDiskCheck, false)))
	m.HandleFunc("PUT /api/v1/disks/{device}/lamp", s.admin(s.diskDo(privhelper.OpDiskBlink, false)))
	m.HandleFunc("PUT /api/v1/disks/{device}/spare", s.admin(s.diskDo(privhelper.OpDiskSpare, false)))
	m.HandleFunc("POST /api/v1/disks/{device}/erase", s.admin(s.diskDo(privhelper.OpDiskErase, false)))
	m.HandleFunc("POST /api/v1/disks/{device}/overwrite", s.admin(s.diskDo(privhelper.OpDiskErase, true)))

	m.HandleFunc("GET /api/v1/tasks", s.admin(s.listTasks))
	m.HandleFunc("POST /api/v1/tasks/{id}/stop", s.admin(s.stopTask))
	m.HandleFunc("GET /api/v1/notices", s.admin(s.notices))
	m.HandleFunc("POST /api/v1/notices/{id}/read", s.admin(s.readNotice))
	m.HandleFunc("GET /api/v1/storage", s.admin(s.storageInfo))
	m.HandleFunc("POST /api/v1/library-films", s.admin(s.filmsPlace))
	m.HandleFunc("GET /api/v1/first-steps", s.admin(s.firstStepsInfo))
	m.HandleFunc("PUT /api/v1/first-steps", s.admin(s.setFirstSteps))
	m.HandleFunc("POST /api/v1/storage/plan", s.admin(s.storagePlan))
	m.HandleFunc("POST /api/v1/storage/pools", s.admin(s.createPool))
	m.HandleFunc("POST /api/v1/storage/pools/{name}/replace", s.admin(s.replaceDisk))
	m.HandleFunc("PUT /api/v1/storage/pools/{name}", s.admin(s.renamePool))
	m.HandleFunc("DELETE /api/v1/storage/pools/{name}", s.admin(s.erasePool))
	m.HandleFunc("GET /api/v1/storage/pools/{name}/contents", s.admin(s.poolContents))
	m.HandleFunc("POST /api/v1/storage/pools/{name}/plan", s.admin(s.planPoolChange))
	m.HandleFunc("POST /api/v1/storage/pools/{name}/change", s.admin(s.changePool))
	m.HandleFunc("POST /api/v1/storage/pools/{name}/change/cancel", s.admin(s.simplePoolOp(privhelper.OpPoolChangeCancel)))
	m.HandleFunc("POST /api/v1/storage/pools/{name}/change/retry", s.admin(s.simplePoolOp(privhelper.OpPoolChangeRetry)))
	m.HandleFunc("POST /api/v1/storage/pools/{name}/recovery-key", s.admin(s.simplePoolOp(privhelper.OpPoolKey)))
	m.HandleFunc("POST /api/v1/storage/pools/{name}/detach", s.admin(s.simplePoolOp(privhelper.OpPoolDetach)))
	m.HandleFunc("GET /api/v1/storage/archives/found", s.admin(s.foundArchives))
	m.HandleFunc("POST /api/v1/storage/archives/attach", s.admin(s.attachArchive))
	m.HandleFunc("PUT /api/v1/storage/archives/{name}", s.admin(s.renameArchive))
	m.HandleFunc("DELETE /api/v1/storage/archives/{name}", s.admin(s.eraseArchive))
	m.HandleFunc("POST /api/v1/storage/archives/{name}/add", s.admin(s.archiveDisk(privhelper.OpArchiveAdd)))
	m.HandleFunc("POST /api/v1/storage/archives/{name}/replace", s.admin(s.archiveDisk(privhelper.OpArchiveReplace)))
	m.HandleFunc("POST /api/v1/storage/archives/{name}/sync", s.admin(s.syncArchive))
	m.HandleFunc("POST /api/v1/storage/archives/{name}/detach", s.admin(s.detachArchive))
	m.HandleFunc("GET /api/v1/storage/found", s.admin(s.foundPools))
	m.HandleFunc("POST /api/v1/storage/attach", s.admin(s.attachPool))

	m.HandleFunc("GET /api/v1/snapshots", s.admin(s.snapshots))
	m.HandleFunc("POST /api/v1/snapshots", s.admin(s.createSnapshot))
	m.HandleFunc("PUT /api/v1/snapshots/{pool}/{subvolume}/policy", s.admin(s.snapshotPolicy))
	m.HandleFunc("POST /api/v1/snapshots/{pool}/resume", s.admin(s.snapshotResume))
	m.HandleFunc("DELETE /api/v1/snapshots/{pool}/{subvolume}/{id}", s.admin(s.deleteSnapshot))
	m.HandleFunc("GET /api/v1/snapshots/{pool}/{subvolume}/{id}/files", s.admin(s.snapshotFiles))
	m.HandleFunc("POST /api/v1/restore/file", s.admin(s.restoreFile))
	m.HandleFunc("POST /api/v1/restore/subvolume", s.admin(s.rollbackSubvolume))
	m.HandleFunc("POST /api/v1/restore/backup", s.admin(s.restoreBackup))

	m.HandleFunc("GET /api/v1/apps", s.admin(s.apps))
	m.HandleFunc("POST /api/v1/apps", s.admin(s.installApp))
	m.HandleFunc("GET /api/v1/apps/catalog", s.admin(s.appCatalog))
	m.HandleFunc("POST /api/v1/apps/compose", s.admin(s.readCompose))
	m.HandleFunc("POST /api/v1/apps/compose/text", s.admin(s.writeCompose))
	m.HandleFunc("GET /api/v1/apps/{id}/compose", s.admin(s.appCompose))
	m.HandleFunc("PUT /api/v1/apps/{id}", s.admin(s.setApp))
	m.HandleFunc("DELETE /api/v1/apps/{id}", s.admin(s.removeApp))
	m.HandleFunc("POST /api/v1/apps/{id}/{action}", s.admin(s.appAction))
	m.HandleFunc("GET /api/v1/apps/{id}/log", s.admin(s.appLog))
	m.HandleFunc("GET /api/v1/files", s.person(s.filePlaces))
	m.HandleFunc("GET /api/v1/files/{place}/list", s.person(s.fileList))
	m.HandleFunc("GET /api/v1/files/{place}/file", s.person(s.fileGet))
	m.HandleFunc("GET /api/v1/files/{place}/zip", s.person(s.fileZip))
	m.HandleFunc("GET /api/v1/files/{place}/versions", s.person(s.fileVersions))
	m.HandleFunc("GET /api/v1/files/{place}/upload", s.person(s.fileUpload))
	m.HandleFunc("PUT /api/v1/files/{place}/upload", s.person(s.fileUpload))
	m.HandleFunc("DELETE /api/v1/files/{place}/upload", s.person(s.fileUpload))
	m.HandleFunc("POST /api/v1/files/{place}/folder", s.person(s.fileFolder))
	m.HandleFunc("POST /api/v1/files/{place}/do/{action}", s.person(s.fileAction))
	m.HandleFunc("GET /api/v1/file-tasks", s.person(s.fileTaskList))
	m.HandleFunc("DELETE /api/v1/file-tasks/{id}", s.person(s.fileTaskStop))

	m.HandleFunc("GET /api/v1/backups", s.admin(s.backups))
	m.HandleFunc("POST /api/v1/backups", s.admin(s.createBackup))
	m.HandleFunc("GET /api/v1/backups/disks", s.admin(s.backupDisks))
	m.HandleFunc("POST /api/v1/backups/disks/format", s.admin(s.formatBackupDisk))
	m.HandleFunc("POST /api/v1/backups/disks/scan", s.admin(s.scanBackupDisk))
	m.HandleFunc("POST /api/v1/backups/host", s.admin(s.backupHost))
	m.HandleFunc("POST /api/v1/backups/connect", s.admin(s.connectBackup))
	m.HandleFunc("PUT /api/v1/backups/{id}", s.admin(s.changeBackup))
	m.HandleFunc("DELETE /api/v1/backups/{id}", s.admin(s.deleteBackup))
	m.HandleFunc("POST /api/v1/backups/{id}/confirm", s.admin(s.confirmBackup))
	m.HandleFunc("POST /api/v1/backups/{id}/run", s.admin(s.runBackup))
	m.HandleFunc("POST /api/v1/backups/{id}/stop", s.admin(s.stopBackup))
	m.HandleFunc("POST /api/v1/backups/{id}/recovery-key", s.admin(s.renewBackupKey))
	m.HandleFunc("GET /api/v1/backups/{id}/copies/{copy}", s.admin(s.inspectCopy))

	m.HandleFunc(mediaPrefix, s.media)

	m.HandleFunc("GET /api/v1/power", s.admin(s.powerStatus))
	m.HandleFunc("POST /api/v1/power/{action}", s.admin(s.power))

	m.HandleFunc("/api/v1/system/update", s.updates)
	m.HandleFunc("/api/v1/system/update/", s.updates)

	m.HandleFunc("/api/", func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusNotFound, "not_found", "no such endpoint")
	})
	s.mux = m
	s.confirm = map[string]pendingAction{}
}

// admin requires an administrator's session and checks CSRF on changing
// methods. Only administrators get sessions; the role is checked again in
// case the session store ever holds other roles.
func (s *Server) admin(h handler) http.HandlerFunc { return s.authed(h, true) }

// person: anybody who logged in, for their own files.
func (s *Server) person(h handler) http.HandlerFunc { return s.authed(h, false) }

func (s *Server) authed(h handler, needAdmin bool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		sess, ok := s.check(w, r, needAdmin)
		if ok {
			s.asTask(w, r, sess, func(w http.ResponseWriter) { h(w, r, sess) })
		}
	}
}

// check authenticates r and writes the error response when it fails.
func (s *Server) check(w http.ResponseWriter, r *http.Request, needAdmin bool) (*auth.Session, bool) {
	c, err := r.Cookie(CookieName)
	if err != nil {
		writeError(w, http.StatusUnauthorized, "unauthorized", "log in first")
		return nil, false
	}
	sess, ok := s.Sessions.Get(c.Value)
	if !ok {
		writeError(w, http.StatusUnauthorized, "unauthorized", "session expired, log in again")
		return nil, false
	}
	if unsafeMethod(r.Method) {
		if !sameOrigin(r) {
			writeError(w, http.StatusForbidden, "csrf", "cross-origin request refused")
			return nil, false
		}
		if !sess.CheckCSRF(r.Header.Get(CSRFHeader)) {
			writeError(w, http.StatusForbidden, "csrf", "missing or wrong "+CSRFHeader)
			return nil, false
		}
	}
	if needAdmin && sess.Role != auth.RoleAdmin {
		writeError(w, http.StatusForbidden, "forbidden", "administrators only")
		return nil, false
	}
	// The role in the session is from the log-in: a user deleted or taken
	// out of the admin groups since (in the console too) loses the session.
	if needAdmin && s.AdminNow != nil && !s.AdminNow(sess.User) {
		s.Sessions.Delete(c.Value)
		s.log().Warn("session ended: no longer an administrator", "user", sess.User, "addr", peerIP(r))
		writeError(w, http.StatusForbidden, NotAdminCode, NotAdminMessage)
		return nil, false
	}
	return sess, true
}

func unsafeMethod(m string) bool {
	return m != http.MethodGet && m != http.MethodHead && m != http.MethodOptions
}

// sameOrigin refuses requests whose Origin (or, without it, Referer) names
// another host. Requests without both (curl, the client app) pass: they
// cannot carry the browser's cookie from another site anyway thanks to
// SameSite=Strict, and still need the CSRF token.
func sameOrigin(r *http.Request) bool {
	src := r.Header.Get("Origin")
	if src == "" {
		src = r.Header.Get("Referer")
	}
	if src == "" {
		return true
	}
	if src == "null" {
		return false
	}
	u, err := url.Parse(src)
	if err != nil {
		return false
	}
	scheme := "https"
	if r.Context().Value(plainKey{}) != nil {
		scheme = "http" // Of this computer itself (Local).
	}
	return u.Scheme == scheme && strings.EqualFold(u.Host, r.Host)
}

type peerKey struct{}

// ConsoleConn is http.Server.ConnContext for the local console socket
// (DIST-039): it notes which local user is on the other end. The uid names
// the client in the audit log and in the log-in limiter, where a TCP client
// has its address. It never authorizes anything, not even uid 0.
func ConsoleConn(ctx context.Context, c net.Conn) context.Context {
	label := "local:uid=unknown"
	if uid, err := authhelper.PeerUID(c); err == nil {
		label = "local:uid=" + strconv.Itoa(uid)
	}
	return context.WithValue(ctx, peerKey{}, label)
}

// peerIP is the client address (the socket's; no proxy headers are trusted),
// or the local user on the console socket.
func peerIP(r *http.Request) string {
	if label, ok := r.Context().Value(peerKey{}).(string); ok {
		return label
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

func (s *Server) audit(r *http.Request, sess *auth.Session, action string, err error, args ...any) {
	attrs := append([]any{"user", sess.User, "addr", peerIP(r), "action", action}, args...)
	if err != nil {
		s.log().Warn("admin action failed", append(attrs, "err", err)...)
		return
	}
	s.log().Info("admin action", attrs...)
}

// readJSON decodes a small JSON body into v, refusing unknown fields.
func readJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	return readLongJSON(w, r, v, maxJSON)
}

// readLongJSON for requests with a text in them.
func readLongJSON(w http.ResponseWriter, r *http.Request, v any, limit int64) bool {
	if ct := r.Header.Get("Content-Type"); ct != "" && !strings.HasPrefix(ct, "application/json") {
		writeError(w, http.StatusUnsupportedMediaType, "bad_request", "send application/json")
		return false
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, limit))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		var long *http.MaxBytesError
		if errors.As(err, &long) {
			writeError(w, http.StatusRequestEntityTooLarge, "too_long", "the request is too long")
			return false
		}
		writeError(w, http.StatusBadRequest, "bad_request", "invalid JSON: "+err.Error())
		return false
	}
	if dec.More() {
		writeError(w, http.StatusBadRequest, "bad_request", "one JSON value expected")
		return false
	}
	return true
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(true)
	_ = enc.Encode(v)
}

// apiError is the error body of every endpoint.
type apiError struct {
	Error   string `json:"error"`
	Message string `json:"message,omitempty"`
}

func writeError(w http.ResponseWriter, status int, code, msg string) {
	writeJSON(w, status, apiError{Error: code, Message: msg})
}

// systemError maps errors of internal/system to HTTP.
func (s *Server) systemError(w http.ResponseWriter, err error) {
	var ce *system.CodeError
	switch {
	case errors.As(err, &ce) && errors.Is(err, system.ErrInvalid):
		writeError(w, http.StatusBadRequest, ce.Code, ce.Text)
	case errors.As(err, &ce):
		writeError(w, http.StatusConflict, ce.Code, ce.Text)
	case errors.Is(err, system.ErrNotFound):
		writeError(w, http.StatusNotFound, "not_found", err.Error())
	case errors.Is(err, system.ErrForbidden):
		writeError(w, http.StatusForbidden, "forbidden", err.Error())
	case errors.Is(err, system.ErrConflict):
		writeError(w, http.StatusConflict, "conflict", err.Error())
	case errors.Is(err, context.DeadlineExceeded):
		writeError(w, http.StatusGatewayTimeout, "timeout", err.Error())
	default:
		s.log().Error("system call", "err", err)
		writeError(w, http.StatusBadGateway, "system", err.Error())
	}
}

func retryAfter(w http.ResponseWriter, d time.Duration) {
	secs := int((d + time.Second - 1) / time.Second)
	w.Header().Set("Retry-After", strconv.Itoa(max(secs, 1)))
}
