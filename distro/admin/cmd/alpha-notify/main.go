// SPDX-License-Identifier: MPL-2.0

// Command alpha-notify records the notices of Kinolune OS (DIST-016) and
// runs the maintenance checks that make them:
//
//	alpha-notify mdadm EVENT ARRAY [DISK]  mdadm --monitor's PROGRAM (/etc/mdadm.conf)
//	alpha-notify smartd                    smartd's -M exec (SMARTD_* environment)
//	alpha-notify collect                   alpha-notify.service: records what the two
//	                                       above sent to the journal
//
// mdadm and smartd run their programs in their own SELinux domains, which
// may log but not write under /var/lib: there the event goes to the journal
// (identifier alpha-notify-event, JSON), and `collect` records it.
//
//	alpha-notify space                     /var and every pool against 85 % and 95 %
//	                                       (alpha-space-check.timer, hourly)
//	alpha-notify scrub                     btrfs scrub of every pool, errors noticed
//	                                       (alpha-scrub.timer, monthly)
//	alpha-notify busy                      what must not be cut off: work on the pools,
//	                                       backups, restores; no automatic restart
//	                                       meanwhile (BUG-397, BUG-877)
//	alpha-notify mounts                    pools stay mounted when a disk dies (BUG-398)
//	alpha-notify health                    the same, and pools without their full set of disks
//	                                       (alpha-pool-health.timer, every 5 minutes;
//	                                       btrfs pools: mdadm --monitor tells about arrays)
//
//	alpha-notify started | stopped         how the computer went down the last time
//	                                       (kinolune-last-stop.service, BUG-852)
//	alpha-notify send                      what is new goes out by mail and ntfy, as
//	                                       /etc/alpha/notify.json says (kinolune-notify.path
//	                                       and .timer, DIST-073)
//
// The admin page lists the notices (/var/lib/alpha/notify).
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"log/syslog"
	"maps"
	"os"
	"os/exec"
	"os/signal"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

var log = slog.New(slog.NewJSONHandler(os.Stderr, nil))

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: alpha-notify mdadm|smartd|space|scrub|started|stopped …")
		os.Exit(2)
	}
	limit := 12 * time.Hour
	if os.Args[1] == "collect" {
		limit = 100 * 365 * 24 * time.Hour // a service: until stopped
	}
	ctx, cancel := context.WithTimeout(context.Background(), limit)
	defer cancel()
	store := &notify.Store{Dir: notify.DefaultDir}
	stops := notify.Stops{Root: "/", Dir: notify.DefaultDir}
	var err error
	switch os.Args[1] {
	case "mdadm":
		args := append(os.Args[2:], "", "", "")
		n, resolve, ok := notify.FromMdadm(args[0], args[1], args[2])
		if ok || resolve != "" {
			err = emit(event{Notice: n, Resolve: resolve, Add: ok})
		}
	case "smartd":
		if n, ok := notify.FromSmartd(os.Getenv); ok {
			err = emit(event{Notice: n, Add: true})
		}
	case "collect":
		err = collect(ctx, store)
	case "space":
		err = space(ctx, store)
	case "scrub":
		ctx, done := signal.NotifyContext(ctx, syscall.SIGTERM, syscall.SIGINT)
		defer done()
		err = tasks.Default().Run(ctx, "", tasks.Task{Kind: "scrub", CanStop: true}, nil, func(ctx context.Context) error { return scrub(ctx, store) })
		if errors.Is(ctx.Err(), context.Canceled) || errors.Is(err, tasks.ErrStopped) {
			err = nil
		}
	case "health":
		if e := storage.KeepMounted(ctx, privhelper.ExecRunner{}, storage.DefaultPaths, false); e != nil {
			log.Error("mounts of the pools", "err", e)
		}
		err = errors.Join(health(ctx, store), archives(ctx, store), privhelper.New(nil, log).Repair(ctx))
	case "send":
		host, _ := os.Hostname()
		err = (&notify.Sender{Store: store, Settings: notify.SettingsPath, Sent: notify.SentPath, Language: notify.Language(), Host: host, Now: time.Now, Log: log}).Send(ctx)
	case "started":
		var n notify.Notice
		var ok bool
		if n, ok, err = stops.Started(); ok {
			err = errors.Join(err, add(ctx, store, n))
		}
	case "stopped":
		err = stops.Stopped()
	case "busy":
		err = busy(ctx, privhelper.ExecRunner{}, os.Stdout, uptime(), heldPath)
	case "mounts":
		err = storage.KeepMounted(ctx, privhelper.ExecRunner{}, storage.DefaultPaths, true)
	default:
		err = fmt.Errorf("unknown command %q", os.Args[1])
	}
	if err != nil {
		log.Error("alpha-notify", "cmd", os.Args[1], "err", err)
		os.Exit(1)
	}
}

// event is what a confined producer hands to `collect` through the journal.
type event struct {
	Notice  notify.Notice `json:"notice"`
	Resolve string        `json:"resolve,omitempty"`
	Add     bool          `json:"add"`
}

const eventTag = "alpha-notify-event"

// emit writes ev to the journal for `collect`.
func emit(ev event) error {
	data, err := json.Marshal(ev)
	if err != nil {
		return err
	}
	w, err := syslog.New(syslog.LOG_WARNING|syslog.LOG_DAEMON, eventTag)
	if err != nil {
		return err
	}
	defer w.Close()
	return w.Warning(string(data))
}

// collect follows the journal for events from emit and records them; the
// cursor in the notices directory makes a restart neither lose nor repeat
// one.
func collect(ctx context.Context, store *notify.Store) error {
	cursorFile := notify.DefaultDir + "/journal.cursor"
	args := []string{"-f", "-o", "json", "SYSLOG_IDENTIFIER=" + eventTag}
	if c, err := os.ReadFile(cursorFile); err == nil && len(c) > 0 {
		args = append(args, "--after-cursor="+strings.TrimSpace(string(c)))
	} else {
		args = append(args, "-b")
	}
	cmd := exec.CommandContext(ctx, "journalctl", args...)
	out, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	sc := bufio.NewScanner(out)
	sc.Buffer(make([]byte, 64<<10), 1<<20)
	for sc.Scan() {
		var entry struct {
			Message any    `json:"MESSAGE"`
			Cursor  string `json:"__CURSOR"`
		}
		if json.Unmarshal(sc.Bytes(), &entry) != nil {
			continue
		}
		msg, _ := entry.Message.(string)
		var ev event
		if json.Unmarshal([]byte(msg), &ev) == nil {
			if ev.Resolve != "" {
				_ = store.Resolve(ev.Resolve)
			}
			if ev.Add {
				if err := add(ctx, store, ev.Notice); err != nil {
					log.Error("record", "err", err)
				}
			}
		}
		if entry.Cursor != "" {
			_ = os.WriteFile(cursorFile, []byte(entry.Cursor), 0o660)
		}
	}
	return cmd.Wait()
}

// add records n and sends it out when it is new or worse.
func add(ctx context.Context, store *notify.Store, n notify.Notice) error {
	return notify.Raise(ctx, store, n, log)
}

func space(ctx context.Context, store *notify.Store) error {
	paths := []string{"/var"}
	for _, p := range storage.List(storage.DefaultPaths) {
		if p.Mounted {
			paths = append(paths, storage.DefaultPaths.Pools+"/"+p.Name)
		}
	}
	for _, a := range archive.List(archive.DefaultPaths) {
		paths = append(paths, archive.DefaultPaths.Media+"/"+a.Name)
	}
	for _, p := range paths {
		var fs syscall.Statfs_t
		if err := syscall.Statfs(p, &fs); err != nil || fs.Blocks == 0 {
			continue
		}
		bs := uint64(fs.Bsize)
		total, avail := fs.Blocks*bs, fs.Bavail*bs
		used := 1 - float64(avail)/float64(total)
		n, resolve, _ := notify.FromSpace(p, used, avail)
		if resolve != "" {
			_ = store.Resolve(resolve)
			continue
		}
		if err := add(ctx, store, n); err != nil {
			return err
		}
	}
	return nil
}

// health notices pools that lost a disk and clears the notice once whole
// again (btrfs; md arrays are watched by mdadm --monitor, whose rebuild
// event clears theirs).
func health(ctx context.Context, store *notify.Store) error {
	for _, p := range storage.List(storage.DefaultPaths) {
		h := storage.Status(ctx, privhelper.ExecRunner{}, storage.DefaultPaths, p.Name, nil)
		if err := change(ctx, store, p, h); err != nil {
			return err
		}
		if h.State == storage.HealthChanging {
			_ = store.Resolve("raid:" + p.Name)
			continue
		}
		if strings.HasPrefix(p.Layout, "mdadm") || h.State == storage.HealthUnknown ||
			h.State == storage.HealthDown || h.State == storage.HealthChecking { // the pages say it
			continue
		}
		key := "raid:" + p.Name
		if h.State == storage.HealthOK {
			_ = store.Resolve(key)
			if err := reserve(ctx, store, p); err != nil {
				return err
			}
			continue
		}
		if h.ReadOnly && !slices.ContainsFunc(h.Members, func(m storage.Member) bool { return m.State != storage.MemberOK }) {
			continue // the disk is back: the pool opens for writing in a moment
		}
		if h.OneCopy {
			// No disk to replace: the system makes the second copy itself.
			if h.State == storage.HealthDegraded {
				mirror(ctx, p.Name)
			}
			continue
		}
		missing := ""
		for _, m := range h.Members {
			if m.State != storage.MemberOK && m.Device != "" {
				missing = m.Device
			}
		}
		n := notify.Notice{Key: key, Code: notify.CodeRAIDDegraded, Level: notify.Critical,
			Params: map[string]string{"array": p.Label(), "disk": missing}}
		if h.State == storage.HealthRebuilding {
			continue // replacing: the notice stays until it is whole
		}
		if err := add(ctx, store, n); err != nil {
			return err
		}
	}
	return nil
}

// change goes on with a change of the disks or the protection that a restart or
// a dead disk has cut off, and tells the person when it has stopped (DIST-046).
func change(ctx context.Context, store *notify.Store, p storage.Pool, h storage.Health) error {
	key := "change:" + p.Name
	if h.Change == nil || h.Change.Error == "" {
		_ = store.Resolve(key)
	}
	switch {
	case h.State != storage.HealthChanging:
		return nil
	case h.Change.Error != "":
		return add(ctx, store, notify.Notice{Key: key, Code: notify.CodePoolChange, Level: notify.Warning, Params: map[string]string{"pool": p.Label()}})
	}
	if err := storage.ResumeChange(ctx, privhelper.ExecRunner{}, storage.DefaultPaths, p); err != nil {
		log.Error("change of a pool", "pool", p.Name, "err", err)
	}
	return nil
}

// archives notices media archives that lost a disk or are not protected, and
// goes on with bringing files back after a restart (DIST-023).
func archives(ctx context.Context, store *notify.Store) error {
	m := &archive.Manager{Run: privhelper.ExecRunner{}, Paths: archive.DefaultPaths}
	var errs []error
	for _, a := range archive.List(m.Paths) {
		s := m.Status(ctx, a)
		if s.State != archive.StateDegraded && s.State != archive.StateDown && s.Last.Restore != "" && s.Last.Error == "" && s.Job == "" {
			errs = append(errs, m.Start(ctx, a, archive.JobRestore))
			continue
		}
		for _, n := range []struct {
			code, level string
			on          bool
			params      map[string]string
		}{
			{notify.CodeArchiveDegraded, notify.Critical, s.State == archive.StateDegraded || s.State == archive.StateDown, nil},
			{notify.CodeArchiveHeld, notify.Warning, s.Last.Held > 0, map[string]string{"files": strconv.Itoa(s.Last.Held)}},
			{notify.CodeArchiveFailed, notify.Warning, s.State == archive.StateFailed && s.Last.Error != "", map[string]string{"error": s.Last.Error}},
			{notify.CodeArchiveLost, notify.Warning, s.Last.Lost > 0, map[string]string{"files": strconv.Itoa(s.Last.Lost)}},
		} {
			key := n.code + ":" + a.Name
			if !n.on {
				_ = store.Resolve(key)
				continue
			}
			params := map[string]string{"pool": a.Label()}
			maps.Copy(params, n.params)
			errs = append(errs, add(ctx, store, notify.Notice{Key: key, Code: n.code, Level: n.level, Params: params}))
		}
	}
	return errors.Join(errs...)
}

// backupWait: an update waits this long for backups, for one or for several in
// turn. The first copy of a large archive over a slow line takes weeks, and one
// that fails begins again; what was sent is not sent again after a restart.
// Updates must not wait for all of it.
const backupWait = 72 * time.Hour

// heldPath remembers since when backups hold an update; a restart clears it.
const heldPath = "/run/kinolune-update-held"

// heldLong notes that backups hold an update and tells whether they have for
// longer than backupWait. The agent asks every minute of its daily window;
// after a longer silence another update is meant.
func heldLong(stamp string, up time.Duration) bool {
	var first, last time.Duration
	data, _ := os.ReadFile(stamp)
	if n, _ := fmt.Sscan(string(data), &first, &last); n != 2 || first > last || last > up || up-last > 36*time.Hour {
		first = up
	}
	if err := os.WriteFile(stamp, fmt.Appendf(nil, "%d %d\n", first, up), 0o600); err != nil {
		log.Error("since when backups hold an update", "err", err)
	}
	return up-first > backupWait
}

// busy prints the pools in which a disk is filled, both copies are compared or
// a change is under way, and the backups and restores that run (BUG-877).
// up is the time since the computer was started, held: see heldPath.
func busy(ctx context.Context, run storage.Runner, w io.Writer, up time.Duration, held string) error {
	for _, p := range storage.List(storage.DefaultPaths) {
		switch h := storage.Status(ctx, run, storage.DefaultPaths, p.Name, nil); h.State {
		case storage.HealthRebuilding, storage.HealthChecking:
			fmt.Fprintf(w, "pool %s: %s\n", p.Label(), h.State)
		case storage.HealthChanging:
			if h.Change.Error == "" {
				fmt.Fprintf(w, "pool %s: %s\n", p.Label(), h.State)
			}
		}
	}
	m := &archive.Manager{Run: run, Paths: archive.DefaultPaths}
	for _, a := range archive.List(m.Paths) {
		// Protecting new files goes on by itself after a restart.
		if s := m.Status(ctx, a); s.Job != "" && s.Last.Restore != "" {
			fmt.Fprintf(w, "archive %s: %s\n", a.Label(), s.State)
		}
	}
	// Both are oneshot units: "activating" as long as they work.
	out, err := run.Run(ctx, "", "systemctl", "show", "-p", "Id,ActiveState",
		"alpha-backup@*.service", "alpha-restore@*.service")
	if err != nil {
		return fmt.Errorf("the backups that run are not known: %w", err)
	}
	var backups []string
	for unit := range strings.SplitSeq(out, "\n\n") {
		p := map[string]string{}
		for line := range strings.Lines(unit) {
			k, v, _ := strings.Cut(strings.TrimSpace(line), "=")
			p[k] = v
		}
		switch {
		case !slices.Contains([]string{"activating", "active", "deactivating"}, p["ActiveState"]):
		case strings.HasPrefix(p["Id"], "alpha-backup@"):
			backups = append(backups, p["Id"])
		default:
			fmt.Fprintf(w, "%s: running\n", p["Id"])
		}
	}
	if len(backups) > 0 && !heldLong(held, up) {
		for _, id := range backups {
			fmt.Fprintf(w, "%s: running\n", id)
		}
	}
	return nil
}

func uptime() time.Duration {
	var ts unix.Timespec
	_ = unix.ClockGettime(unix.CLOCK_MONOTONIC, &ts)
	return time.Duration(ts.Nano())
}

// hourly is true once an hour for a stamp.
func hourly(stamp string) bool {
	if fi, err := os.Stat(stamp); err == nil && time.Since(fi.ModTime()) < time.Hour {
		return false
	}
	_ = os.Remove(stamp)
	_ = os.WriteFile(stamp, nil, 0o600)
	return true
}

// reserve keeps room for replacing a disk (BUG-420), and tells the person
// before a disk dies when the pool is too full for it.
func reserve(ctx context.Context, store *notify.Store, p storage.Pool) error {
	pool := p.Name
	if !hourly("/run/kinolune-reserve-" + pool) {
		return nil
	}
	key := "reserve:" + pool
	err := storage.Reserve(ctx, privhelper.ExecRunner{}, storage.DefaultPaths, pool)
	switch {
	case err == nil:
		_ = store.Resolve(key)
	case errors.Is(err, storage.ErrNoReserve):
		return add(ctx, store, notify.Notice{Key: key, Code: notify.CodeNoReserve, Level: notify.Warning, Params: map[string]string{"pool": p.Label()}})
	default:
		log.Error("room for a replacement", "pool", pool, "err", err)
	}
	return nil
}

// mirror starts the second copy (BUG-396), at most once an hour: when it
// fails, say on a full pool, it fails again at once.
func mirror(ctx context.Context, pool string) {
	if !hourly("/run/kinolune-mirror-" + pool) {
		return
	}
	if err := storage.Mirror(ctx, privhelper.ExecRunner{}, storage.DefaultPaths, pool); err != nil {
		log.Error("second copy", "pool", pool, "err", err)
		return
	}
	log.Info("part of the pool lies on one disk only, making the second copy", "pool", pool)
}

var statRE = regexp.MustCompile(`(?m)^\s*(\w+_errors):\s*(\d+)`)

func scrub(ctx context.Context, store *notify.Store) error {
	for _, p := range storage.List(storage.DefaultPaths) {
		if !p.Mounted {
			continue
		}
		dir := storage.DefaultPaths.Pools + "/" + p.Name
		if storage.ReadOnly(dir) {
			continue // a disk is missing: nothing to compare with, nothing may be put right
		}
		cmd := exec.CommandContext(ctx, "btrfs", "scrub", "start", "-B", "-R", dir)
		// Killing it would leave the kernel at work.
		cmd.Cancel = func() error { return exec.Command("btrfs", "scrub", "cancel", dir).Run() }
		out, err := cmd.CombinedOutput()
		if ctx.Err() != nil {
			return context.Cause(ctx) // neither good nor bad: the next one is in a month
		}
		errs, fixed := 0, 0
		uncorrectable := 0
		for _, m := range statRE.FindAllStringSubmatch(string(out), -1) {
			v, _ := strconv.Atoi(m[2])
			switch m[1] {
			case "corrected_errors":
				fixed += v
			case "uncorrectable_errors":
				uncorrectable += v
			case "read_errors", "csum_errors", "verify_errors", "super_errors":
				errs += v
			}
		}
		log.Info("scrub", "pool", p.Name, "errors", errs, "corrected", fixed, "uncorrectable", uncorrectable, "err", err)
		key := "scrub:" + p.Name
		if errs+uncorrectable == 0 && err == nil {
			_ = store.Resolve(key)
			storage.Checked(storage.DefaultPaths, p)
			continue
		}
		// Errors fixed from a copy are a warning; what could not be fixed is critical.
		level := notify.Warning
		if uncorrectable > 0 || err != nil {
			level = notify.Critical
		}
		n := notify.Notice{Key: key, Code: notify.CodeScrubErrors, Level: level,
			Params: map[string]string{"pool": p.Label(), "errors": strconv.Itoa(errs + uncorrectable)}}
		if e := add(ctx, store, n); e != nil {
			return e
		}
	}
	return nil
}
