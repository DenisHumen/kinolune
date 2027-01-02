// SPDX-License-Identifier: MPL-2.0

// Command alpha-admin-priv is the root helper of the admin backend for
// users, Samba and SSH (DIST-018, internal/privhelper).
//
//	alpha-admin-priv               serve one request on the socket in stdin
//	                               (alpha-admin-priv@.service, Accept=yes)
//	alpha-admin-priv render-samba  render the Samba configuration, import the
//	                               installer's Samba password, create the
//	                               users' folders (alpha-samba-config.service)
//	alpha-admin-priv snapshots     make due snapshots, clean old ones
//	                               (alpha-snapshots.timer, DIST-027)
//	alpha-admin-priv personal-folders  mount the personal folders, which
//	                               have versions of their own
//	                               (kinolune-personal-folders.service)
//	alpha-admin-priv ups           watch the uninterruptible power supply
//	                               (kinolune-ups.service)
//	alpha-admin-priv backups       start due backups (alpha-backups.timer)
//	alpha-admin-priv backup ID     one backup job (alpha-backup@ID.service)
//	alpha-admin-priv restore ID    one restore (alpha-restore@ID.service)
//	alpha-admin-priv apps-boot     go on with jobs of apps (alpha-apps.service, DIST-050)
//	alpha-admin-priv apps-newer    look for newer versions (alpha-apps-newer.timer)
//	alpha-admin-priv app-job ID    one job of an app
//	alpha-admin-priv app-folders ID, app-folders-off ID
//	                               the folders an app was given, around its run
//
// It must be built with `-tags pam` (cgo + PAM headers): the administrator's
// password is checked with PAM; a build without the tag refuses every
// change to users.
package main

import (
	"context"
	"flag"
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"os/user"
	"slices"
	"strconv"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/desktop"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

func main() {
	allowUser := flag.String("allow-user", "alpha-admin", "the only non-root user that may ask (the web daemon)")
	timeout := flag.Duration("timeout", 100*time.Second, "time limit for one request")
	ops := flag.String("ops", "accounts", "what this helper does: accounts (users, Samba, SSH), storage (pools, versions of files and shared folders, DIST-015: its own unit with access to disks) backup (copies, DIST-027: its own unit with the network) or apps (DIST-050)")
	flag.Parse()
	log := slog.New(slog.NewJSONHandler(os.Stderr, nil))
	h := privhelper.New(authhelper.NewSystem(), log)
	h.KeepHomes = desktop.Here()
	switch *ops {
	case "accounts":
		h.Refuse = slices.Concat(privhelper.StorageOps, privhelper.SnapshotOps, privhelper.FolderOps, privhelper.LibraryOps, privhelper.BackupOps, privhelper.NotifyOps, privhelper.AppOps)
	case "storage":
		h.Only = slices.Concat(privhelper.StorageOps, privhelper.SnapshotOps, privhelper.FolderOps, privhelper.LibraryOps)
	case "backup":
		// It has the network, and so can send a letter.
		h.Only = slices.Concat(privhelper.BackupOps, privhelper.NotifyOps)
	case "apps":
		h.Only = privhelper.AppOps
	default:
		fmt.Fprintf(os.Stderr, "unknown -ops %q\n", *ops)
		os.Exit(2)
	}
	if job, ok := jobs[flag.Arg(0)]; ok {
		// Hours, not seconds; a stop lets restic remove its lock.
		ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
		defer stop()
		if err := h.RunJob(ctx, flag.Arg(0), flag.Arg(1), func(ctx context.Context) error { return job(ctx, h, flag.Arg(1)) }); err != nil {
			log.Error(flag.Arg(0), "id", flag.Arg(1), "err", err)
			stop()
			os.Exit(1)
		}
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), *timeout)
	defer cancel()

	if flag.Arg(0) == "render-samba" {
		if err := h.RenderBoot(ctx); err != nil {
			log.Error("render-samba", "err", err)
			os.Exit(1)
		}
		return
	}
	if flag.NArg() > 0 {
		fmt.Fprintf(os.Stderr, "unknown command %q\n", flag.Arg(0))
		os.Exit(2)
	}
	if !authhelper.Available() {
		log.Warn("built without PAM: every change to users is refused")
	}
	f := os.NewFile(0, "socket")
	conn, err := net.FileConn(f)
	f.Close()
	if err != nil {
		log.Error("stdin is not a socket (run from alpha-admin-priv.socket)", "err", err)
		os.Exit(1)
	}
	defer conn.Close()
	if err := serve(ctx, conn, h, *allowUser, *timeout, log); err != nil {
		log.Error("priv helper", "err", err)
		os.Exit(1)
	}
}

// jobs of the timers (DIST-027).
var jobs = map[string]func(ctx context.Context, h *privhelper.Helper, id string) error{
	"snapshots": func(ctx context.Context, h *privhelper.Helper, _ string) error {
		h.TidyFolders(ctx)
		return h.SnapshotManager(ctx).Tick(ctx)
	},
	"personal-folders": func(ctx context.Context, h *privhelper.Helper, _ string) error {
		return h.PlaceFiles(ctx)
	},
	// The uninterruptible power supply (DIST-076).
	"ups": func(ctx context.Context, h *privhelper.Helper, _ string) error { return h.WatchUPS(ctx) },
	// Shared folders (DIST-047).
	"move-folder":  func(ctx context.Context, h *privhelper.Helper, id string) error { return h.MoveFolder(ctx, id) },
	"tidy-folders": func(ctx context.Context, h *privhelper.Helper, _ string) error { h.TidyFolders(ctx); return nil },
	// A library goes to another pool (DIST-048).
	"move-library": func(ctx context.Context, h *privhelper.Helper, id string) error { return h.MoveLibrary(ctx, id) },
	// A pool gets other disks or another protection (DIST-046).
	"change-pool": func(ctx context.Context, h *privhelper.Helper, pool string) error { return h.ChangePool(ctx, pool) },
	// One disk (DIST-070).
	privhelper.JobDiskCheck: diskJob(privhelper.JobDiskCheck),
	privhelper.JobDiskRead:  diskJob(privhelper.JobDiskRead),
	privhelper.JobDiskBlink: diskJob(privhelper.JobDiskBlink),
	privhelper.JobDiskErase: diskJob(privhelper.JobDiskErase),
	"backups":               func(ctx context.Context, h *privhelper.Helper, _ string) error { return h.BackupManager(ctx).Tick(ctx) },
	"backup": func(ctx context.Context, h *privhelper.Helper, id string) error {
		return h.BackupManager(ctx).Job(ctx, id)
	},
	"restore": func(ctx context.Context, h *privhelper.Helper, id string) error {
		return h.BackupManager(ctx).RestoreJob(ctx, id)
	},
	// Media archives (DIST-023).
	"archives":            func(ctx context.Context, h *privhelper.Helper, _ string) error { return h.ArchivesNightly(ctx) },
	"archive-nightly":     archiveJob(archive.JobNightly),
	"archive-sync":        archiveJob(archive.JobSync),
	"archive-sync-anyway": archiveJob(archive.JobSyncAnyway),
	"archive-restore":     archiveJob(archive.JobRestore),
	// Apps (DIST-050).
	apps.Jobs:         appJob(func(ctx context.Context, m *apps.Manager, id string) error { return m.Job(ctx, id) }),
	"app-folders":     appJob(func(ctx context.Context, m *apps.Manager, id string) error { return m.OpenFolders(ctx, id) }),
	"app-folders-off": appJob(func(_ context.Context, m *apps.Manager, id string) error { m.CloseFolders(id); return nil }),
	"apps-boot":       appJob(func(ctx context.Context, m *apps.Manager, _ string) error { m.Tidy(ctx); return nil }),
	"apps-newer":      appJob(func(ctx context.Context, m *apps.Manager, _ string) error { m.LookForNewer(ctx); return nil }),
}

func appJob(job func(context.Context, *apps.Manager, string) error) func(context.Context, *privhelper.Helper, string) error {
	return func(ctx context.Context, h *privhelper.Helper, id string) error {
		m, err := h.Apps()
		if err != nil {
			return err
		}
		return job(ctx, m, id)
	}
}

func archiveJob(job string) func(context.Context, *privhelper.Helper, string) error {
	return func(ctx context.Context, h *privhelper.Helper, name string) error {
		return h.ArchiveJob(ctx, name, job)
	}
}

func diskJob(job string) func(context.Context, *privhelper.Helper, string) error {
	return func(ctx context.Context, h *privhelper.Helper, disk string) error { return h.DiskJob(ctx, job, disk) }
}

// serve answers one request on conn if the peer is root or allowUser.
func serve(ctx context.Context, conn net.Conn, h *privhelper.Helper, allowUser string, timeout time.Duration, log *slog.Logger) error {
	_ = conn.SetDeadline(time.Now().Add(timeout))
	uid, err := authhelper.PeerUID(conn)
	if err != nil {
		return fmt.Errorf("peer credentials: %w", err)
	}
	if uid != 0 {
		u, err := user.Lookup(allowUser)
		if err != nil || u.Uid != strconv.Itoa(uid) {
			log.Warn("refused peer", "uid", uid)
			return fmt.Errorf("peer uid %d may not ask", uid)
		}
	}
	return h.Serve(ctx, conn)
}
