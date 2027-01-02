// SPDX-License-Identifier: MPL-2.0

// Command kinolune-console manages a Kinolune OS server from its own screen,
// over SSH or a serial port (DIST-039).
//
//	kinolune-console [--lang ru|en|uk] [--plain]
//
// It has no rights of its own: everything goes through alpha-admin, which
// asks for the name and the password of an administrator.
package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"slices"
	"strings"
	"syscall"
	"time"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/x/term"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/internal/plain"
	_ "github.com/DenisHumen/kinolune/distro/console/internal/quiet" // before Bubble Tea
	"github.com/DenisHumen/kinolune/distro/console/internal/ui"
	"github.com/DenisHumen/kinolune/distro/i18n"
)

// version is set at build time: -ldflags "-X main.version=…".
var version = "dev"

const socket = "/run/alpha-admin/console.sock"

// mode is how the program talks to this terminal.
type mode struct {
	lang   string
	follow bool // the terminal names no language: that of the server
	plain  bool
	ascii  bool
	screen bool // the server's own screen
	serial bool
	linux  bool // a Linux console, tty1 to tty6
	mouse  bool
}

type flags struct {
	lang, socket           string
	plain, screen, version bool
}

func parse(args []string, stderr io.Writer) (flags, error) {
	var f flags
	fs := flag.NewFlagSet("kinolune-console", flag.ContinueOnError)
	fs.SetOutput(stderr)
	fs.StringVar(&f.lang, "lang", "", "language: ru, en or uk")
	fs.BoolVar(&f.plain, "plain", false, "lines and numbers instead of a full screen (also KINOLUNE_TUI=plain, NO_COLOR)")
	fs.BoolVar(&f.screen, "screen", false, "the server's own screen: leaving returns to the log-in")
	fs.StringVar(&f.socket, "socket", socket, "socket of alpha-admin")
	fs.BoolVar(&f.version, "version", false, "print the version")
	if err := fs.Parse(args); err != nil {
		return f, err
	}
	if fs.NArg() > 0 {
		return f, fmt.Errorf("unexpected argument %q", fs.Arg(0))
	}
	if f.lang != "" && !slices.Contains(i18n.Langs, f.lang) {
		return f, fmt.Errorf("no language %q: use %s", f.lang, strings.Join(i18n.Langs, ", "))
	}
	return f, nil
}

func first(env func(string) string, names ...string) string {
	for _, n := range names {
		if v := env(n); v != "" {
			return v
		}
	}
	return ""
}

// pick chooses the mode from the flags and the environment.
func pick(f flags, env func(string) string, outTTY bool) mode {
	term := env("TERM")
	charset := strings.ToLower(first(env, "LC_ALL", "LC_CTYPE", "LANG"))
	m := mode{lang: f.lang, screen: f.screen,
		ascii:  !strings.Contains(charset, "utf-8") && !strings.Contains(charset, "utf8"),
		serial: strings.HasPrefix(term, "vt"), linux: term == "linux"}
	m.plain = f.plain || env("KINOLUNE_TUI") == "plain" || env("NO_COLOR") != "" || term == "dumb" || term == "" || !outTTY
	if m.lang == "" {
		m.lang = i18n.Match(first(env, "LC_ALL", "LC_MESSAGES", "LANG"))
		m.follow = f.screen || m.lang == ""
	}
	if m.lang == "" {
		m.lang = "en"
	}
	for _, x := range []string{"xterm", "tmux", "screen", "rxvt", "alacritty", "foot"} {
		m.mouse = m.mouse || !f.screen && strings.HasPrefix(term, x)
	}
	return m
}

func main() {
	f, err := parse(os.Args[1:], os.Stderr)
	switch {
	case errors.Is(err, flag.ErrHelp):
		return
	case err != nil:
		fmt.Fprintln(os.Stderr, "kinolune-console:", err)
		os.Exit(2)
	case f.version:
		fmt.Println(version)
		return
	}
	if !term.IsTerminal(os.Stdin.Fd()) {
		// A password from a pipe would end up in a script.
		fmt.Fprintln(os.Stderr, "kinolune-console: the input is not a terminal")
		os.Exit(2)
	}
	code, err := run(f, pick(f, os.Getenv, term.IsTerminal(os.Stdout.Fd())))
	if err != nil {
		fmt.Fprintln(os.Stderr, "kinolune-console:", err)
		code = 1
	}
	os.Exit(code)
}

func run(f flags, how mode) (int, error) {
	// SIGHUP: the SSH connection broke.
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGHUP, syscall.SIGTERM, os.Interrupt)
	defer stop()
	c := client.New(f.socket)
	// Whatever ends the program, the session on the server ends too.
	defer func() { c.Logout(context.Background()) }()
	o := ui.Options{Client: c, Lang: how.lang, Follow: how.follow, ASCII: how.ascii, Console: how.linux, Kiosk: how.screen, Still: how.plain, Ctx: ctx, Addr: address()}
	if !how.screen {
		o.User = os.Getenv("USER")
	}
	if o.User == "root" {
		o.User = "" // root does not manage the server
	}
	if how.screen && how.linux && !how.plain {
		o.TextSize, o.KeepFont = textSize(os.Stdin)
	}
	m := ui.New(o)
	if how.plain {
		return 0, talk(ctx, m, o.User)
	}
	opts := []tea.ProgramOption{tea.WithAltScreen(), tea.WithContext(ctx), tea.WithoutSignalHandler()}
	if how.serial {
		opts = append(opts, tea.WithFPS(1))
		askSize(os.Stdin, os.Stdout)
	}
	if how.mouse {
		opts = append(opts, tea.WithMouseCellMotion())
	}
	_, err := tea.NewProgram(m, opts...).Run()
	if ctx.Err() != nil {
		return 0, nil
	}
	return m.Code(), err
}

// talk is the plain mode. A signal cannot interrupt the reading of a line, so
// the program ends without waiting for it.
func talk(ctx context.Context, m *ui.Model, user string) error {
	fd := os.Stdin.Fd()
	was, err := term.GetState(fd)
	if err != nil {
		return err
	}
	in := bufio.NewReader(os.Stdin)
	done := make(chan error, 1)
	go func() {
		done <- plain.Run(m, plain.IO{Out: os.Stdout, User: user, Line: func() (string, error) { return in.ReadString('\n') },
			Secret: func() (string, error) {
				b, err := term.ReadPassword(fd)
				fmt.Println()
				return string(b), err
			}})
	}()
	select {
	case err := <-done:
		return err
	case <-ctx.Done():
		fmt.Println()
		return term.Restore(fd, was) // the echo, if a password was being read
	}
}

// address is this server's address for the header, looked up at most every
// ten seconds.
func address() func() string {
	var last string
	var at time.Time
	return func() string {
		if time.Since(at) > 10*time.Second {
			last, at = ownAddress(), time.Now()
		}
		return last
	}
}

func ownAddress() string {
	// Choosing a route sends nothing; 192.0.2.1 is an address for examples.
	if c, err := net.Dial("udp4", "192.0.2.1:9"); err == nil {
		defer c.Close()
		if a, ok := c.LocalAddr().(*net.UDPAddr); ok && !a.IP.IsLoopback() {
			return a.IP.String()
		}
	}
	list, err := net.InterfaceAddrs()
	if err != nil {
		return ""
	}
	for _, a := range list {
		if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil && n.IP.IsGlobalUnicast() {
			return n.IP.String()
		}
	}
	return ""
}
