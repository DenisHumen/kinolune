// SPDX-License-Identifier: MPL-2.0

package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"slices"
	"time"

	"golang.org/x/sys/unix"

	"github.com/DenisHumen/kinolune/distro/installer/internal/disks"
	"github.com/DenisHumen/kinolune/distro/installer/internal/tui"
	"github.com/DenisHumen/kinolune/distro/installer/internal/web"
)

// webStateFile is where the page tells the screens its PIN; for root alone.
const webStateFile = "/run/alpha-live/web.json"

// runWeb serves the installer to a browser on the same network (DIST-021).
func runWeb(ctx context.Context, args []string, stdout, stderr io.Writer, e env) error {
	fs := flag.NewFlagSet("web", flag.ContinueOnError)
	fs.SetOutput(stderr)
	listen := fs.String("listen", ":443", "address of the page (HTTPS)")
	redirect := fs.String("redirect", ":80", "address that sends plain HTTP to the page; empty: none")
	dryRun := fs.Bool("dry-run", false, "go through every step and print the plan; touch nothing")
	from := fs.String("from", "", "use a recorded disk snapshot (implies --dry-run)")
	answersPath := fs.String("answers", "", "pre-fill the form from an answer file (repeat install)")
	editionArg := editionFlag(fs)
	pin := fs.String("pin", "", "use this PIN instead of a random one (tests)")
	stateFile := fs.String("state", webStateFile, "tell the screens the PIN in FILE")
	logPath := fs.String("log", "/run/alpha-installer/install.log", "full installation log")
	lockPath := fs.String("lock", "/run/alpha-live/install.lock", "lock shared with the consoles")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if fs.NArg() > 0 {
		return fmt.Errorf("unexpected argument %q", fs.Arg(0))
	}
	t := &tuiEnv{e: e, src: e.live, resolve: e.resolve, dryRun: *dryRun, smart: true, sysRoot: "/",
		lockPath: *lockPath, logPath: *logPath, payloadSize: podmanImageSize}
	if *from != "" {
		t.src, t.resolve, t.dryRun, t.smart, t.snapshot = disks.Dir(*from), nil, true, false, true
	}
	if !t.dryRun && !e.isRoot() {
		return errors.New("the installation must run as root (or add --dry-run)")
	}
	edition, err := chooseEdition(*editionArg, e.edition, t.dryRun)
	if err != nil {
		return err
	}
	opt := web.Options{Version: version, Edition: edition, DryRun: t.dryRun, BIOS: !t.dryRun && !e.uefi(), PIN: *pin, StateFile: *stateFile}
	if opt.PIN == "" {
		opt.PIN = web.NewPIN()
	}
	if *answersPath != "" {
		base, err := loadBase(*answersPath, edition)
		if err != nil {
			return err
		}
		opt.Base = base
	}
	if !t.dryRun {
		opt.Power = func(action string) {
			time.AfterFunc(time.Second, func() { livePower(action) }) // the answer goes out first
		}
		// The stick may be out before «Reboot»: nothing of this program may
		// have to be read from it then (BUG-032).
		opt.Installed = func() { _ = unix.Mlockall(unix.MCL_CURRENT) }
	}
	srv := web.New(t, opt)
	if *stateFile != "" {
		defer os.Remove(*stateFile)
	}

	cert, err := web.Certificate(time.Now())
	if err != nil {
		return err
	}
	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		return err
	}
	page := &http.Server{Handler: srv.Handler(), ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 30 * time.Second,
		IdleTimeout: 2 * time.Minute, MaxHeaderBytes: 16 << 10, ErrorLog: nil,
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12}}
	failed := make(chan error, 1)
	go func() { failed <- page.ServeTLS(ln, "", "") }()
	defer page.Close()
	if *redirect != "" {
		plain := &http.Server{Addr: *redirect, Handler: http.HandlerFunc(web.Redirect), ReadHeaderTimeout: 10 * time.Second, MaxHeaderBytes: 16 << 10}
		go func() {
			if err := plain.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
				fmt.Fprintln(stderr, "no redirect from plain HTTP:", err)
			}
		}()
		defer plain.Close()
	}
	fmt.Fprintf(stdout, "The installer is on https://%s\n", ln.Addr())
	if *pin == "" && !t.snapshot && e.isRoot() {
		go stickPIN(ctx, srv, t)
	}
	select {
	case err := <-failed:
		return err
	case <-ctx.Done():
		return nil
	}
}

// stickPIN takes the PIN of a USB stick; for a minute, because sticks and the
// person come late. Nothing is looked for once somebody is in.
func stickPIN(ctx context.Context, srv *web.Server, t *tuiEnv) {
	for range 12 {
		list, _ := disks.Probe(t.src, disks.Options{})
		if pin := web.PINFromStick(ctx, quiet(t.e.runner, io.Discard), list, "/run/alpha-installer/pin"); pin != "" {
			srv.SetPIN(pin)
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(5 * time.Second):
		}
	}
}

// livePower is live_power of alpha-live-power.sh: reboot or power off without
// reading anything from the medium, which may be gone (BUG-032).
func livePower(action string) {
	last := "b"
	if action == tui.ActionPowerOff {
		last = "o"
	}
	for _, key := range []string{"s", "u", last} {
		_ = os.WriteFile("/proc/sysrq-trigger", []byte(key), 0)
	}
}

// readWebState is what the screens show about the page; nil: it does not run.
func readWebState(path string) *tui.WebState {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var s tui.WebState
	if json.Unmarshal(b, &s) != nil || s.PIN == "" {
		return nil
	}
	s.Addresses = lanAddresses()
	return &s
}

// lanAddresses are the IPv4 addresses of the wired ports.
func lanAddresses() []string {
	var out []string
	for _, i := range tui.ReadInterfaces("/") {
		ifc, err := net.InterfaceByName(i.Name)
		if err != nil {
			continue
		}
		addrs, _ := ifc.Addrs()
		for _, a := range addrs {
			if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil && n.IP.IsGlobalUnicast() {
				out = append(out, n.IP.String())
			}
		}
	}
	slices.Sort(out)
	return out
}
