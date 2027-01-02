// SPDX-License-Identifier: MPL-2.0

// Command alpha-updated is the update agent of the NAS OS: it checks,
// downloads and applies OS images with bootc, rolls back, and reboots only
// in the maintenance window when nobody is watching. API: JSON over the unix
// socket /run/alpha-updated/api.sock; the user of the Kinolune session gets
// a narrower one, /run/alpha-updated/session.sock, authorized by polkit
// (DIST-036). See distro/updated/README.md.
package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"os/user"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/updated/internal/agent"
	"github.com/DenisHumen/kinolune/distro/updated/internal/api"
	"github.com/DenisHumen/kinolune/distro/updated/internal/bootc"
	"github.com/DenisHumen/kinolune/distro/updated/internal/rollout"
	"github.com/DenisHumen/kinolune/distro/updated/internal/settings"
	"github.com/DenisHumen/kinolune/distro/updated/internal/varsnap"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "alpha-updated:", err)
		os.Exit(1)
	}
}

func run() error {
	if len(os.Args) > 1 && os.Args[1] == "var-restore" {
		return varRestore()
	}
	stateDir := os.Getenv("STATE_DIRECTORY") // set by systemd StateDirectory=
	if stateDir == "" {
		stateDir = "/var/lib/alpha/updated"
	}
	var (
		socketPath  = flag.String("socket", "/run/alpha-updated/api.sock", "unix socket when not socket-activated")
		socketGroup = flag.String("socket-group", "alpha-admin", "group that may use the socket (when not socket-activated)")
		state       = flag.String("state-dir", stateDir, "settings and state directory")
		bootcPath   = flag.String("bootc", "/usr/bin/bootc", "bootc binary")
		versionFile = flag.String("version-file", "/usr/share/alpha/version", "image version file")
		mediaURL    = flag.String("media-activity-url", envOr("ALPHA_MEDIA_ACTIVITY_URL", "https://127.0.0.1:8487/api/v1/system/activity"),
			"media server activity endpoint that can veto a reboot; empty disables the veto; http:// only for a server without TLS")
		mediaCert = flag.String("media-cert", envOr("ALPHA_MEDIA_TLS_CERT", "/var/lib/alpha-media/tls/server.crt"),
			"media server certificate whose SHA-256 is pinned for the activity request")
		localVeto = flag.Bool("local-session-veto", false,
			"no automatic reboot while this machine plays sound or its desktop is open (Kinolune OS Desktop, DIST-042)")
		defaultAuto = flag.String("default-auto", string(settings.AutoInstall),
			"automatic mode until the user chooses one: off, download or install")
		rebootCmd = flag.String("reboot-command", "systemctl reboot", "command that reboots the machine")
		interval  = flag.Duration("check-interval", 6*time.Hour, "time between automatic checks")
		tick      = flag.Duration("tick", time.Minute, "scheduler step")
		delay     = flag.Duration("start-delay", 2*time.Minute, "wait before the first scheduler step (network, media server)")
		logLevel  = flag.String("log-level", "info", "debug, info, warn or error")
		varSnaps  = flag.Bool("var-snapshots", true, "snapshot the @var subvolume before an update and restore it after a failed one (DIST-010)")
		varKeep   = flag.Int("var-keep", 3, "how many /var snapshots to keep")
		chanURL   = flag.String("channels-url", envOr("ALPHA_CHANNELS_URL", "https://denishumen.github.io/kinolune/updates/os/{channel}.json"),
			"signed channel manifest, {channel} replaced (DIST-012)")
		chanKey = flag.String("channels-key", "/usr/share/alpha/keys/channels.pub",
			"minisign key of the channel manifests; without it the staged rollout is off")
		machineID     = flag.String("machine-id", "/etc/machine-id", "file with this device's id (rollout cohort)")
		sessionSocket = flag.String("session-socket", "",
			"socket for the user of the Kinolune session when not socket-activated (DIST-036); empty: none")
		sessionGroup = flag.String("session-group", "kinolune", "group that may use the session socket (when not socket-activated)")
		pkcheckPath  = flag.String("pkcheck", "/usr/bin/pkcheck", "pkcheck binary that authorizes session requests")
	)
	flag.Parse()

	var lvl slog.Level
	if err := lvl.UnmarshalText([]byte(*logLevel)); err != nil {
		return err
	}
	log := slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: lvl}))

	ver := readVersion(*versionFile)
	var veto agent.Vetoer = agent.NoVeto{}
	if *mediaURL != "" {
		veto = agent.HTTPVeto{URL: *mediaURL, CertFile: *mediaCert, Logger: log}
	}
	if *localVeto {
		veto = agent.MultiVeto{veto, agent.LocalSessionVeto{Proc: "/proc"}}
	}
	veto = agent.MultiVeto{agent.PoolVeto{Command: []string{"/usr/libexec/alpha/alpha-notify", "busy"}}, veto}
	auto := settings.Settings{Channel: "stable", Auto: settings.AutoMode(*defaultAuto), Window: settings.Default().Window}
	if err := auto.Validate(); err != nil {
		return fmt.Errorf("-default-auto: %w", err)
	}
	rebootArgs := strings.Fields(*rebootCmd)
	if len(rebootArgs) == 0 {
		return errors.New("-reboot-command is empty")
	}
	rebooter := agent.RebootFunc(func(ctx context.Context) error {
		out, err := exec.CommandContext(ctx, rebootArgs[0], rebootArgs[1:]...).CombinedOutput()
		if err != nil {
			return fmt.Errorf("%s: %w: %s", *rebootCmd, err, strings.TrimSpace(string(out)))
		}
		return nil
	})

	cfg := agent.Config{
		StateDir:      *state,
		DefaultAuto:   auto.Auto,
		CheckInterval: *interval,
		DefaultRepo:   ver["ALPHA_IMAGE_REPO"],
		OSVersion:     ver["ALPHA_OS_VERSION"],
		Logger:        log,
	}
	if *varSnaps {
		cfg.VarSnap = &lockedVarSnap{m: &varsnap.Manager{Keep: *varKeep, Log: log}}
		cfg.BootHealthy = bootComplete
	}
	if src, err := rolloutSource(*chanURL, *chanKey, *machineID); err != nil {
		log.Warn("staged rollout off", "reason", err)
	} else {
		cfg.Rollout = src
		log.Info("staged rollout on", "manifests", *chanURL)
	}
	bc := bootc.Client{R: bootc.ExecRunner{Path: *bootcPath},
		EnforceSignaturePolicy: ver["ALPHA_SIGNATURE_POLICY"] == "enforce"}
	a := agent.New(cfg, bc, veto, rebooter)

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	lns, err := listeners(*socketPath, *socketGroup, *sessionSocket, *sessionGroup)
	if err != nil {
		return err
	}
	attrs := []any{"socket", lns.api.Addr().String(), "socket_activated", lns.activated,
		"state_dir", *state, "os_version", ver["ALPHA_OS_VERSION"], "media_veto", *mediaURL != "", "local_session_veto", *localVeto}
	if lns.session != nil {
		attrs = append(attrs, "session_socket", lns.session.Addr().String())
	}
	log.Info("alpha-updated started", attrs...)

	a.Start(ctx)
	apiSrv := &api.Server{A: a, Log: log}
	srv := apiSrv.NewHTTPServer()
	errc := make(chan error, 2)
	go func() { errc <- srv.Serve(lns.api) }()
	var sessionSrv *http.Server
	if lns.session != nil {
		sessionSrv = apiSrv.NewSessionHTTPServer(api.Pkcheck{Path: *pkcheckPath})
		go func() { errc <- sessionSrv.Serve(lns.session) }()
	}
	go a.Run(ctx, *delay, *tick)

	select {
	case <-ctx.Done():
	case err := <-errc:
		if !errors.Is(err, http.ErrServerClosed) {
			return err
		}
	}
	log.Info("shutting down")
	sctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_ = srv.Shutdown(sctx)
	if sessionSrv != nil {
		_ = sessionSrv.Shutdown(sctx)
	}
	a.Wait()
	return nil
}

// rolloutSource is the staged rollout (DIST-012): the signed manifests at
// url, verified with the minisign keys in keyFile (one per line; comment
// lines skipped). An error turns the rollout off.
func rolloutSource(url, keyFile, machineFile string) (*rollout.Source, error) {
	if url == "" {
		return nil, errors.New("no manifest URL")
	}
	data, err := os.ReadFile(keyFile)
	if err != nil {
		return nil, fmt.Errorf("no manifest key: %w", err)
	}
	var keys []rollout.PublicKey
	for _, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "untrusted comment:") || strings.HasPrefix(line, "#") {
			continue
		}
		k, err := rollout.ParsePublicKey(line)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", keyFile, err)
		}
		keys = append(keys, k)
	}
	if len(keys) == 0 {
		return nil, fmt.Errorf("%s: no key", keyFile)
	}
	id, err := os.ReadFile(machineFile)
	if err != nil || strings.TrimSpace(string(id)) == "" {
		return nil, fmt.Errorf("no machine id in %s", machineFile)
	}
	return &rollout.Source{URL: url, Keys: keys, MachineID: strings.TrimSpace(string(id))}, nil
}

func envOr(k, def string) string {
	if v, ok := os.LookupEnv(k); ok {
		return v
	}
	return def
}

// sockets are the listeners of the agent: the API of the admin backend and,
// on Kinolune OS, the session socket of the device's own screen (DIST-036).
type sockets struct {
	api, session net.Listener
	activated    bool
}

// listeners takes the sockets from systemd (LISTEN_FDS, by
// FileDescriptorName: "api" and "session"; one unnamed socket is the API)
// or creates them.
func listeners(apiPath, apiGroup, sessionPath, sessionGroup string) (sockets, error) {
	if pid, _ := strconv.Atoi(os.Getenv("LISTEN_PID")); pid == os.Getpid() {
		if n, _ := strconv.Atoi(os.Getenv("LISTEN_FDS")); n >= 1 {
			names := strings.Split(os.Getenv("LISTEN_FDNAMES"), ":")
			os.Unsetenv("LISTEN_PID")
			os.Unsetenv("LISTEN_FDS")
			os.Unsetenv("LISTEN_FDNAMES")
			s := sockets{activated: true}
			for i := range n {
				f := os.NewFile(uintptr(3+i), "alpha-updated.socket")
				ln, err := net.FileListener(f)
				f.Close()
				if err != nil {
					return sockets{}, fmt.Errorf("socket activation: %w", err)
				}
				name := ""
				if i < len(names) {
					name = names[i]
				}
				switch {
				case name == "session":
					s.session = ln
				case s.api == nil:
					s.api = ln
				default:
					ln.Close()
				}
			}
			if s.api == nil {
				return sockets{}, errors.New("socket activation: no API socket")
			}
			return s, nil
		}
	}
	var s sockets
	var err error
	if s.api, err = listen(apiPath, apiGroup); err != nil {
		return sockets{}, err
	}
	if sessionPath != "" {
		if s.session, err = listen(sessionPath, sessionGroup); err != nil {
			s.api.Close()
			return sockets{}, err
		}
	}
	return s, nil
}

// listen creates a unix socket that only root and group may use.
func listen(path, group string) (net.Listener, error) {
	if err := os.MkdirAll(dirOf(path), 0o755); err != nil {
		return nil, err
	}
	_ = os.Remove(path) // stale socket of a previous run
	ln, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(path, 0o660); err != nil {
		ln.Close()
		return nil, err
	}
	if group != "" {
		if g, err := user.LookupGroup(group); err == nil {
			if gid, err := strconv.Atoi(g.Gid); err == nil {
				_ = os.Chown(path, -1, gid)
			}
		}
	}
	return ln, nil
}

func dirOf(p string) string {
	if i := strings.LastIndex(p, "/"); i > 0 {
		return p[:i]
	}
	return "."
}

// readVersion parses KEY=VALUE lines of /usr/share/alpha/version.
func readVersion(path string) map[string]string {
	m := map[string]string{}
	f, err := os.Open(path)
	if err != nil {
		return m
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		if k, v, ok := strings.Cut(strings.TrimSpace(sc.Text()), "="); ok {
			m[k] = v
		}
	}
	return m
}

// lockedVarSnap serialises calls: Manager mounts one directory at a time.
type lockedVarSnap struct {
	mu sync.Mutex
	m  *varsnap.Manager
}

func (l *lockedVarSnap) Prepare(ctx context.Context, p varsnap.Pending) (varsnap.Pending, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.m.Prepare(ctx, p)
}

func (l *lockedVarSnap) Confirm(ctx context.Context) error {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.m.Confirm(ctx)
}

func (l *lockedVarSnap) State(ctx context.Context) (varsnap.State, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.m.State(ctx)
}

// bootComplete: greenboot's required checks passed (boot-complete.target).
func bootComplete(ctx context.Context) bool {
	return exec.CommandContext(ctx, "systemctl", "is-active", "--quiet", "boot-complete.target").Run() == nil
}

// varRestore runs early in boot (alpha-var-restore.service, before
// var.mount): it puts /var back to the pre-update snapshot when the OS came
// back to the old deployment after the update had booted (DIST-010).
func varRestore() error {
	log := slog.New(slog.NewTextHandler(os.Stderr, nil))
	if _, err := os.Stat("/run/ostree-booted"); err != nil {
		log.Info("not an ostree system, nothing to do")
		return nil
	}
	booted, err := varsnap.BootedChecksum("/proc/cmdline", "/sysroot")
	if err != nil {
		log.Warn("cannot tell the booted deployment, the /var marker is kept", "err", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	act, err := (&varsnap.Manager{Log: log}).Boot(ctx, booted)
	if errors.Is(err, varsnap.ErrNoLayout) {
		log.Info("no @var subvolume, nothing to do", "reason", err)
		return nil
	}
	if err != nil {
		return err
	}
	if act == varsnap.BootRestored {
		// For alpha-notify: this /var is from a running system (BUG-852).
		if err := os.WriteFile("/run/kinolune-var-restored", nil, 0o644); err != nil {
			log.Warn("say that /var came back", "err", err)
		}
	}
	log.Info("var-restore done", "booted", booted, "action", string(act))
	return nil
}
