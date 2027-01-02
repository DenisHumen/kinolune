// SPDX-License-Identifier: MPL-2.0

// Command alpha-admin is the admin backend of the NAS OS (DIST-013): login
// with OS users, REST over the system D-Bus services and a proxy to the
// update agent, over HTTPS with a self-signed certificate, LAN only by
// default. See distro/admin/README.md.
package main

import (
	"context"
	"crypto/tls"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/desktop"
	"github.com/DenisHumen/kinolune/distro/admin/internal/files"
	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/metrics"
	"github.com/DenisHumen/kinolune/distro/admin/internal/netpolicy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/server"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tlscert"
	"github.com/DenisHumen/kinolune/distro/admin/internal/updproxy"
)

type options struct {
	listen        string
	httpListen    string
	stateDir      string
	authSocket    string
	privSocket    string
	storageSocket string
	backupSocket  string
	updatedSocket string
	mediaSocket   string
	consoleSocket string
	installInfo   string
	versionFile   string
	adminGroups   string
	allowPublic   bool
	allowNet      string
	journalctl    string
	logLevel      string
	filesSocket   string
	appsSocket    string
	desktop       bool
}

func main() {
	var o options
	flag.StringVar(&o.listen, "listen", ":443", "HTTPS address")
	flag.StringVar(&o.httpListen, "http-listen", ":80", "plain HTTP address that only redirects to HTTPS and answers /health (empty: off)")
	flag.StringVar(&o.stateDir, "state-dir", "/var/lib/alpha/admin", "state directory (TLS certificate)")
	flag.StringVar(&o.authSocket, "auth-socket", "/run/alpha-admin/auth.sock", "socket of the password helper (alpha-admin-auth)")
	flag.StringVar(&o.privSocket, "priv-socket", "/run/alpha-admin/priv.sock", "socket of the users/Samba/SSH helper (alpha-admin-priv)")
	flag.StringVar(&o.storageSocket, "storage-socket", "/run/alpha-admin/storage.sock", "socket of the storage helper (alpha-admin-priv -ops storage, DIST-015)")
	flag.StringVar(&o.appsSocket, "apps-socket", "/run/alpha-admin/apps.sock", "socket of the apps helper (alpha-admin-priv -ops apps, DIST-050)")
	flag.StringVar(&o.backupSocket, "backup-socket", "/run/alpha-admin/backup.sock", "socket of the backup helper (alpha-admin-priv -ops backup, DIST-027)")
	flag.StringVar(&o.filesSocket, "files-socket", "/run/alpha-admin/files.sock", "socket of the files helper (alpha-admin-files, DIST-049)")
	flag.StringVar(&o.updatedSocket, "updated-socket", updproxy.DefaultSocket, "API socket of alpha-updated")
	flag.StringVar(&o.mediaSocket, "media-socket", mediaproxy.DefaultSocket, "door of the media server (DIST-048)")
	flag.StringVar(&o.consoleSocket, "console-socket", "", "make the socket of the terminal interface here when systemd passes none (development)")
	flag.StringVar(&o.installInfo, "install-info", server.InstallInfoPath, "install.json written by the installer")
	flag.StringVar(&o.versionFile, "version-file", "/usr/share/alpha/version", "OS version file")
	flag.StringVar(&o.adminGroups, "admin-groups", strings.Join(auth.DefaultAdminGroups, ","), "groups whose members are administrators")
	flag.BoolVar(&o.allowPublic, "allow-public", false, "also accept clients from public addresses (not only LAN)")
	flag.StringVar(&o.allowNet, "allow-net", "", "extra client networks on top of the LAN, comma-separated CIDR (e.g. 100.64.0.0/10 for Tailscale; CGNAT is not LAN)")
	flag.StringVar(&o.journalctl, "journalctl", "journalctl", "journalctl binary")
	flag.StringVar(&o.logLevel, "log-level", "info", "debug, info, warn, error")
	flag.BoolVar(&o.desktop, "desktop", desktop.Here(), "the server inside Kinolune OS Desktop (DIST-062): http://localhost without a certificate, libraries of people's folders")
	flag.Parse()

	var level slog.Level
	if err := level.UnmarshalText([]byte(o.logLevel)); err != nil {
		fmt.Fprintln(os.Stderr, "alpha-admin: bad -log-level:", err)
		os.Exit(2)
	}
	log := slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: level}))
	if err := run(o, log); err != nil {
		log.Error("alpha-admin stopped", "err", err)
		os.Exit(1)
	}
}

func run(o options, log *slog.Logger) error {
	extra, err := netpolicy.ParseNetworks(o.allowNet)
	if err != nil {
		return fmt.Errorf("-allow-net: %w", err)
	}
	hostname, _ := server.Hostname()
	cert, err := tlscert.LoadOrCreate(o.stateDir, hostname, time.Now())
	if err != nil {
		return err
	}
	if cert.Generated {
		log.Info("generated TLS certificate", "fingerprint", cert.Fingerprint)
	}
	install, err := server.LoadInstallInfo(o.installInfo)
	if err != nil {
		log.Warn("install.json unreadable, continuing without it", "err", err)
	}
	bus, err := system.SystemBus()
	if err != nil {
		return fmt.Errorf("system bus: %w", err)
	}
	defer bus.Close()

	// The summary graphs (DIST-040): an hour of load, sampled in memory.
	sampler := &metrics.Sampler{}
	// And a day of it by who takes it (DIST-074), kept over a restart.
	load := &metrics.Load{File: filepath.Join(o.stateDir, "load.jsonl")}

	srv := &server.Server{
		Verifier:    &authhelper.Client{Socket: o.authSocket, Timeout: 15 * time.Second},
		Sessions:    auth.NewStore(),
		Limiter:     auth.NewLimiter(auth.DefaultLimiterConfig, nil),
		AdminGroups: splitList(o.adminGroups),
		Services:    &system.Systemd{Bus: bus, Journalctl: o.journalctl},
		Network:     &system.NetworkManager{Bus: bus, Log: log},
		Firewall:    &system.Firewalld{Bus: bus},
		Disks:       &system.UDisks{Bus: bus, SystemUUIDs: install.SystemUUIDs()},
		Power:       &system.Logind{Bus: bus},
		Updates:     updproxy.New(o.updatedSocket),
		Media:       mediaproxy.New(o.mediaSocket),
		Accounts:    &privhelper.Client{Socket: o.privSocket},
		// Building a pool: wiping, an array, mkfs (minutes on big disks).
		Storage:    &privhelper.Client{Socket: o.storageSocket, Timeout: 330 * time.Second},
		Backups:    &privhelper.Client{Socket: o.backupSocket, Timeout: 170 * time.Second},
		Apps:       &privhelper.Client{Socket: o.appsSocket, Timeout: 110 * time.Second},
		Files:      &files.Client{Socket: o.filesSocket},
		Notices:    &notify.Store{Dir: notify.DefaultDir},
		Tasks:      tasks.Default(),
		Metrics:    sampler,
		Load:       load,
		Logins:     auth.Logins{File: filepath.Join(o.stateDir, "logins.json")},
		FirstSteps: filepath.Join(o.stateDir, "first-steps.json"),
		AdminNow: func(user string) bool {
			return auth.DefaultGroupFiles.IsAdminNow(user, splitList(o.adminGroups))
		},
		Info: server.Info{
			OSVersion:      server.ReadOSVersion(o.versionFile),
			TLSFingerprint: cert.Fingerprint,
			Install:        install, InstallPath: o.installInfo,
		},
		Log: log,
	}
	if o.desktop {
		srv.Info.Edition = desktop.Edition
	}

	rejected := func(a net.Addr) { log.Warn("refused non-LAN client", "addr", a.String()) }
	policy := func(l net.Listener) *netpolicy.Listener {
		return &netpolicy.Listener{Listener: l, AllowPublic: o.allowPublic, Extra: extra, Rejected: rejected}
	}
	ln, err := net.Listen("tcp", o.listen)
	if err != nil {
		return err
	}
	tlsLn := tls.NewListener(policy(ln), &tls.Config{
		Certificates: []tls.Certificate{cert.TLS},
		MinVersion:   tls.VersionTLS12,
		NextProtos:   []string{"h2", "http/1.1"},
	})
	httpsSrv := &http.Server{
		Handler:           srv,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      90 * time.Second,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    64 << 10,
		ErrorLog:          slog.NewLogLogger(log.Handler(), slog.LevelDebug),
	}
	errs := make(chan error, 3)
	go func() { errs <- httpsSrv.Serve(tlsLn) }()

	// The terminal interface on this machine (DIST-039): the same API and the
	// same log-in without the network and the certificate. A client is named
	// by its uid in the log and in the limiter, nothing more.
	consoleLn, err := consoleListener(o.consoleSocket)
	if err != nil {
		return err
	}
	var consoleSrv *http.Server
	if consoleLn != nil {
		consoleSrv = &http.Server{
			Handler:           srv,
			ConnContext:       server.ConsoleConn,
			ReadHeaderTimeout: 10 * time.Second,
			ReadTimeout:       30 * time.Second,
			WriteTimeout:      90 * time.Second,
			IdleTimeout:       120 * time.Second,
			MaxHeaderBytes:    64 << 10,
			ErrorLog:          slog.NewLogLogger(log.Handler(), slog.LevelDebug),
		}
		go func() { errs <- consoleSrv.Serve(consoleLn) }()
		log.Info("terminal interface socket", "socket", consoleLn.Addr().String())
	}
	log.Info("alpha-admin listening", "https", o.listen, "http", o.httpListen, "lan_only", !o.allowPublic, "extra_networks", fmt.Sprint(extra),
		"fingerprint", cert.Fingerprint, "pam_helper", o.authSocket)

	var httpSrv *http.Server
	if o.httpListen != "" {
		hl, err := net.Listen("tcp", o.httpListen)
		if err != nil {
			return err
		}
		httpSrv = &http.Server{
			Handler:           redirect(o.listen),
			ReadHeaderTimeout: 10 * time.Second,
			ReadTimeout:       10 * time.Second,
			WriteTimeout:      10 * time.Second,
			MaxHeaderBytes:    16 << 10,
			ErrorLog:          slog.NewLogLogger(log.Handler(), slog.LevelDebug),
		}
		if o.desktop {
			// The same pages as over HTTPS, for the browser of this computer.
			httpSrv.Handler = srv.Local(httpSrv.Handler)
			httpSrv.ReadTimeout, httpSrv.WriteTimeout = httpsSrv.ReadTimeout, httpsSrv.WriteTimeout
			httpSrv.MaxHeaderBytes = httpsSrv.MaxHeaderBytes
		}
		go func() {
			errs <- httpSrv.Serve(policy(hl))
		}()
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	go sampler.Run(ctx)
	go load.Run(ctx)
	go srv.KeepMedia(ctx)
	go srv.KeepNotices(ctx)
	go srv.FirstFilms(ctx, notify.Language())
	go srv.KeepLibraryMove(ctx)
	if o.desktop {
		go srv.KeepHomeFolders(ctx, desktop.SettingsPath, filepath.Join(o.stateDir, "home-folders.json"))
	}
	defer stop()
	select {
	case err := <-errs:
		if !errors.Is(err, http.ErrServerClosed) {
			return err
		}
	case <-ctx.Done():
		log.Info("stopping")
	}
	shutdown, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if httpSrv != nil {
		_ = httpSrv.Shutdown(shutdown)
	}
	if consoleSrv != nil {
		_ = consoleSrv.Shutdown(shutdown)
	}
	return httpsSrv.Shutdown(shutdown)
}

// consoleListener is the socket of the terminal interface: the one systemd
// passes (alpha-admin-console.socket, FileDescriptorName=console), else one
// made at path (development; empty: none). nil when there is neither.
func consoleListener(path string) (net.Listener, error) {
	if pid, _ := strconv.Atoi(os.Getenv("LISTEN_PID")); pid == os.Getpid() {
		n, _ := strconv.Atoi(os.Getenv("LISTEN_FDS"))
		names := strings.Split(os.Getenv("LISTEN_FDNAMES"), ":")
		os.Unsetenv("LISTEN_PID")
		os.Unsetenv("LISTEN_FDS")
		os.Unsetenv("LISTEN_FDNAMES")
		files := make([]*os.File, n)
		for i := range files {
			files[i] = os.NewFile(uintptr(3+i), "socket-activation")
		}
		return consoleFrom(files, names)
	}
	if path == "" {
		return nil, nil
	}
	// A socket left by a killed process; anything else at path is an error.
	if st, err := os.Lstat(path); err == nil && st.Mode()&os.ModeSocket != 0 {
		_ = os.Remove(path)
	}
	return net.Listen("unix", path)
}

// consoleFrom takes the passed socket named "console" and closes the files.
func consoleFrom(files []*os.File, names []string) (net.Listener, error) {
	var out net.Listener
	var err error
	for i, f := range files {
		if out == nil && err == nil && i < len(names) && names[i] == "console" {
			out, err = net.FileListener(f)
		}
		f.Close()
	}
	if err != nil {
		return nil, fmt.Errorf("socket activation: %w", err)
	}
	return out, nil
}

// redirect answers /health and /healthz on plain HTTP (greenboot and VM
// checks) and sends everything else to HTTPS on the same host.
func redirect(httpsAddr string) http.Handler {
	_, port, _ := net.SplitHostPort(httpsAddr)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/health" || r.URL.Path == "/healthz" {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"service":"alpha-admin","status":"ok"}` + "\n"))
			return
		}
		host := r.Host
		if h, _, err := net.SplitHostPort(host); err == nil {
			host = h
		}
		if strings.Contains(host, ":") {
			host = "[" + host + "]"
		}
		if host == "" {
			host = "localhost"
		}
		if port != "" && port != "443" {
			host += ":" + port
		}
		target := "https://" + host + r.URL.RequestURI()
		http.Redirect(w, r, target, http.StatusMovedPermanently)
	})
}

func splitList(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}
