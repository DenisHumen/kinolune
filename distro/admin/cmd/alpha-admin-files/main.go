// SPDX-License-Identifier: MPL-2.0

// Command alpha-admin-files does one operation on the files of one person for
// the web daemon (DIST-049, internal/files). systemd starts it per connection
// (alpha-admin-files.socket, Accept=yes) as root; it checks the ticket of the
// log-in, becomes that person and only then looks at any file.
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
	"strconv"
	"syscall"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/files"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

func main() {
	allowUser := flag.String("allow-user", "alpha-admin", "the only non-root user that may ask (the web daemon)")
	keyPath := flag.String("ticket-key", authhelper.TicketKeyPath, "key of the tickets")
	flag.Parse()
	log := slog.New(slog.NewJSONHandler(os.Stderr, nil))
	if err := run(*allowUser, *keyPath, log); err != nil {
		log.Error("files helper", "err", err)
		os.Exit(1)
	}
}

func run(allowUser, keyPath string, log *slog.Logger) error {
	f := os.NewFile(0, "socket")
	conn, err := net.FileConn(f)
	f.Close()
	if err != nil {
		return fmt.Errorf("stdin is not a socket (run from alpha-admin-files.socket): %w", err)
	}
	defer conn.Close()
	uid, err := authhelper.PeerUID(conn)
	if err != nil {
		return fmt.Errorf("peer credentials: %w", err)
	}
	if uid != 0 {
		if u, err := user.Lookup(allowUser); err != nil || u.Uid != strconv.Itoa(uid) {
			return fmt.Errorf("peer uid %d may not ask", uid)
		}
	}
	key, err := authhelper.TicketKey(keyPath)
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	h := files.Helper{
		Key: key, Accounts: auth.DefaultGroupFiles, Become: files.Become, Places: files.Places, Log: log,
		Settings: func() (samba.Settings, error) { return samba.LoadSettings(samba.SettingsPath) },
	}
	return h.Serve(ctx, conn)
}
