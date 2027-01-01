// SPDX-License-Identifier: MPL-2.0

package ups

import (
	"bufio"
	"context"
	"errors"
	"io"
	"log/slog"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
)

// How long things may take.
const (
	// A flicker of the light is no news and no reason to believe the numbers:
	// many UPSes show a wrong runtime right after the switch.
	settled = 10 * time.Second
	// The runtime that is left for closing files.
	closing = 180
	// No word from the UPS for so long: it is lost; lost on battery, the
	// server is turned off, as nobody will say when the battery ends.
	silent = 30 * time.Second
	ping   = 5 * time.Second
)

// Watcher watches one UPS.
type Watcher struct {
	Dir      string // RunDir
	Settings string // SettingsPath
	OwnConf  string // OwnConf
	Drivers  string // folder of NUT's drivers
	// Scan prints a ups.conf with the UPSes on USB.
	Scan func(ctx context.Context) (string, error)
	// Devices on USB now: a device that comes while Scan looks is not missed.
	Devices func() []string
	// PowerOff the server; called again until the process ends.
	PowerOff func(ctx context.Context) error
	Raise    func(notify.Notice)
	Resolve  func(key string)
	Now      func() time.Time
	Log      *slog.Logger

	vars     map[string]string
	heard    time.Time // the last word of a UPS that answers
	fresh    bool      // the driver says its data are good
	st       Status
	outage   time.Time // when the power went out
	told     bool      // a notice about it was sent
	off      time.Time // when the server was last told to turn off
	lostTold bool
	notices  chan func()
}

// New watcher of the real system.
func New(log *slog.Logger, raise func(notify.Notice), resolve func(string)) *Watcher {
	return &Watcher{Dir: RunDir, Settings: SettingsPath, OwnConf: OwnConf, Drivers: "/usr/libexec/nut",
		Scan: func(ctx context.Context) (string, error) {
			out, err := exec.CommandContext(ctx, "nut-scanner", "--usb_scan", "--disp_nut_conf", "--quiet").Output()
			return string(out), err
		},
		Devices: func() []string {
			d, _ := filepath.Glob("/sys/bus/usb/devices/*")
			return d
		},
		PowerOff: func(ctx context.Context) error {
			// -i: a copy that is being made does not hold the power.
			return exec.CommandContext(ctx, "systemctl", "poweroff", "-i").Run()
		},
		Raise: raise, Resolve: resolve, Now: time.Now, Log: log}
}

// Watch until ctx ends. Without a UPS it returns at once: udev starts the
// service again when something is plugged in.
func (w *Watcher) Watch(ctx context.Context) error {
	// What an earlier start left: the power is there, or it is told again.
	for _, k := range []string{"ups:battery", "ups:lost"} {
		w.Resolve(k)
	}
	_ = os.Remove(filepath.Join(w.Dir, "status.json"))
	_ = os.Remove(filepath.Join(w.Dir, "killpower"))
	driver, conf, err := w.find(ctx)
	if err != nil || driver == "" {
		return err
	}
	w.Log.Info("a UPS", "driver", driver)
	if err := os.WriteFile(filepath.Join(w.Dir, "ups.conf"), []byte(conf), 0o644); err != nil {
		return err
	}

	// Notices go out to the network, which may be dark as well: nothing here
	// waits for them.
	w.notices = make(chan func(), 32)
	sent := make(chan struct{})
	go func() {
		defer close(sent)
		for f := range w.notices {
			f()
		}
	}()
	defer func() {
		close(w.notices)
		select {
		case <-sent:
		case <-time.After(5 * time.Second):
		}
	}()

	w.vars, w.heard = map[string]string{}, w.Now()
	w.st = Status{State: Lost, Since: w.Now()}
	lines := make(chan string)
	go w.drive(ctx, driver, lines)
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return nil
		case l := <-lines:
			w.hear(l)
		case <-tick.C:
			w.decide(ctx)
		}
	}
}

// find the UPS: the owner's own section, or what is on USB.
func (w *Watcher) find(ctx context.Context) (driver, conf string, err error) {
	if b, err := os.ReadFile(w.OwnConf); err == nil {
		if driver, conf = section(string(b)); driver != "" {
			return driver, conf, nil
		}
		w.Log.Warn("no UPS in the file", "path", w.OwnConf)
	}
	for {
		before := w.Devices()
		out, err := w.Scan(ctx)
		if driver, conf = section(out); driver != "" {
			return driver, conf, nil
		}
		if slices.Equal(before, w.Devices()) || ctx.Err() != nil {
			return "", "", err
		}
	}
}

// drive keeps the driver running and passes on what it says.
func (w *Watcher) drive(ctx context.Context, driver string, lines chan<- string) {
	state := filepath.Join(w.Dir, "state")
	for ctx.Err() == nil {
		cmd := exec.CommandContext(ctx, filepath.Join(w.Drivers, driver), "-a", "ups", "-F")
		cmd.Env = append(os.Environ(), "NUT_CONFPATH="+w.Dir, "NUT_STATEPATH="+state, "NUT_ALTPIDPATH="+state)
		cmd.Cancel = func() error { return cmd.Process.Signal(os.Interrupt) }
		cmd.WaitDelay = 5 * time.Second
		cmd.Stdout, cmd.Stderr = os.Stderr, os.Stderr
		done := make(chan error, 1)
		if err := cmd.Start(); err != nil {
			done <- err
		} else {
			go func() { done <- cmd.Wait() }()
		}
		for alive := true; alive; {
			w.listen(ctx, filepath.Join(state, driver+"-ups"), lines)
			select {
			case err := <-done:
				w.Log.Warn("the driver has ended", "err", err)
				alive = false
			case <-time.After(time.Second):
			}
		}
		select {
		case <-ctx.Done():
		case <-time.After(5 * time.Second):
		}
	}
}

// listen to the driver's socket until it closes or is silent.
func (w *Watcher) listen(ctx context.Context, path string, lines chan<- string) {
	c, err := net.Dial("unix", path)
	if err != nil {
		return // not there yet
	}
	stop := context.AfterFunc(ctx, func() { c.Close() })
	defer stop()
	defer c.Close()
	if _, err := io.WriteString(c, "DUMPALL\n"); err != nil {
		return
	}
	go func() {
		for {
			time.Sleep(ping)
			if _, err := io.WriteString(c, "PING\n"); err != nil {
				return
			}
		}
	}()
	r := bufio.NewReader(c)
	for {
		_ = c.SetReadDeadline(time.Now().Add(3 * ping))
		l, err := r.ReadString('\n')
		if err != nil {
			if !errors.Is(err, io.EOF) && ctx.Err() == nil {
				w.Log.Warn("the driver is silent", "err", err)
			}
			return
		}
		select {
		case lines <- strings.TrimSpace(l):
		case <-ctx.Done():
			return
		}
	}
}

// hear one line of the driver.
func (w *Watcher) hear(line string) {
	f := words(line)
	if len(f) == 0 {
		return
	}
	switch {
	case f[0] == "SETINFO" && len(f) >= 3:
		w.vars[f[1]] = f[2]
	case f[0] == "DELINFO" && len(f) >= 2:
		delete(w.vars, f[1])
	case f[0] == "DATAOK":
		w.fresh = true
	case f[0] == "DATASTALE":
		w.fresh = false
	}
	if w.fresh {
		w.heard = w.Now()
	}
}

// decide what the state is, and whether it is time to turn off.
func (w *Watcher) decide(ctx context.Context) {
	now := w.Now()
	flags := strings.Fields(w.vars["ups.status"])
	has := func(f string) bool { return slices.Contains(flags, f) }
	st := Status{Model: w.model(), Charge: number(w.vars["battery.charge"]), Load: number(w.vars["ups.load"]),
		Runtime: number(w.vars["battery.runtime"]), BatteryOld: has("RB"), Since: w.st.Since}
	if st.Runtime != nil && *st.Runtime == 0 {
		st.Runtime = nil // cheap UPSes: not known; a real 0 comes with LB
	}

	lost := now.Sub(w.heard) >= silent
	dark := has("OB") && !has("OL")
	limit := LoadSettings(w.Settings).Charge
	switch {
	case dark && w.outage.IsZero():
		w.outage = now
	case !dark && !lost && !w.outage.IsZero() && len(flags) > 0:
		w.back(now)
	}
	passed := now.Sub(w.outage)
	why := ""
	switch {
	case lost && dark:
		why = "the UPS went silent on battery"
	case dark && has("LB"):
		why = "the UPS says that its battery is low"
	case dark && has("FSD"):
		why = "the UPS turns off"
	case dark && passed >= settled && st.Charge != nil && *st.Charge <= limit:
		why = "the charge is at the limit"
	case dark && passed >= settled && st.Runtime != nil && *st.Runtime <= closing:
		why = "minutes are left"
	}
	switch {
	case why != "" || !w.off.IsZero():
		st.State = Low
	case dark:
		st.State = Battery
	case lost || len(flags) == 0:
		st.State = Lost
	default:
		st.State = Online
	}
	if st.State != w.st.State {
		st.Since = now
		w.Log.Info("the UPS", "state", st.State, "status", w.vars["ups.status"], "charge", w.vars["battery.charge"], "runtime", w.vars["battery.runtime"])
	}
	w.publish(st)

	switch {
	case st.State == Low:
		w.turnOff(ctx, now, why)
	case st.State == Battery && !w.told && passed >= settled:
		w.told = true
		w.raise(notify.Notice{Key: "ups:battery", Code: notify.CodeUPSBattery, Level: notify.Warning, Params: map[string]string{"charge": percent(st.Charge)}})
	}
	if gone := lost && !dark; gone != w.lostTold {
		if w.lostTold = gone; gone {
			w.raise(notify.Notice{Key: "ups:lost", Code: notify.CodeUPSLost, Level: notify.Warning})
		} else {
			w.resolve("ups:lost")
		}
	}
}

// back: the power is there again. Once the server is being turned off, it
// goes on: the UPS gives power again by itself.
func (w *Watcher) back(now time.Time) {
	if !w.off.IsZero() {
		return
	}
	if w.told {
		w.resolve("ups:battery")
		min := strconv.Itoa(max(1, int(now.Sub(w.outage).Round(time.Minute).Minutes())))
		w.raise(notify.Notice{Key: "ups:back", Code: notify.CodeUPSBack, Level: notify.Info, Params: map[string]string{"minutes": min}})
	}
	w.outage, w.told = time.Time{}, false
}

// turnOff the server, again every ten seconds if it did not work.
func (w *Watcher) turnOff(ctx context.Context, now time.Time, why string) {
	if !w.off.IsZero() && now.Sub(w.off) < 10*time.Second {
		return
	}
	if w.off.IsZero() {
		w.Log.Warn("the server is turned off: the power is out", "why", why)
		// For the last step of the shutdown, when all files are closed.
		if err := os.WriteFile(filepath.Join(w.Dir, "killpower"), nil, 0o600); err != nil {
			w.Log.Error("the UPS will not be turned off", "err", err)
		}
		w.resolve("ups:battery")
		w.raise(notify.Notice{Key: "ups:shutdown", Code: notify.CodeUPSShutdown, Level: notify.Critical})
	}
	w.off = now
	if err := w.PowerOff(ctx); err != nil {
		w.Log.Error("poweroff", "err", err)
	}
}

func (w *Watcher) raise(n notify.Notice) { w.later(func() { w.Raise(n) }) }
func (w *Watcher) resolve(key string)    { w.later(func() { w.Resolve(key) }) }

func (w *Watcher) later(f func()) {
	select {
	case w.notices <- f:
	default: // the network hangs; the light is more important
		w.Log.Warn("a notice was dropped")
	}
}

// publish the status if it is another one.
func (w *Watcher) publish(st Status) {
	same := func(a, b *int) bool { return (a == nil) == (b == nil) && (a == nil || *a == *b) }
	o := w.st
	if o.State == st.State && o.Model == st.Model && o.BatteryOld == st.BatteryOld && o.Since.Equal(st.Since) &&
		same(o.Charge, st.Charge) && same(o.Load, st.Load) && same(o.Runtime, st.Runtime) && exists(filepath.Join(w.Dir, "status.json")) {
		return
	}
	if st.BatteryOld != o.BatteryOld {
		if st.BatteryOld {
			w.raise(notify.Notice{Key: "ups:old", Code: notify.CodeUPSOld, Level: notify.Warning})
		} else {
			w.resolve("ups:old")
		}
	}
	w.st = st
	if err := writeJSON(filepath.Join(w.Dir, "status.json"), st); err != nil {
		w.Log.Error("status", "err", err)
	}
}

func (w *Watcher) model() string {
	get := func(a, b string) string {
		if v := strings.TrimSpace(w.vars[a]); v != "" {
			return v
		}
		return strings.TrimSpace(w.vars[b])
	}
	mfr, model := get("device.mfr", "ups.mfr"), get("device.model", "ups.model")
	if strings.HasPrefix(strings.ToLower(model), strings.ToLower(mfr)) {
		mfr = ""
	}
	return strings.TrimSpace(mfr + " " + model)
}

func percent(n *int) string {
	if n == nil {
		return "?"
	}
	return strconv.Itoa(*n)
}

func exists(p string) bool { _, err := os.Stat(p); return err == nil }
