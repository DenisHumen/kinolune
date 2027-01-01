// SPDX-License-Identifier: MPL-2.0

package ups

import (
	"context"
	"log/slog"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
)

func TestSection(t *testing.T) {
	driver, conf := section("Scanning USB bus.\n[nutdev1]\n\tdriver = \"usbhid-ups\"\n\tport = \"auto\"\n\t# x\n\tvendorid = \"051D\"\n[nutdev2]\n\tdriver = \"blazer_usb\"\n")
	if driver != "usbhid-ups" || conf != "[ups]\n\tdriver = \"usbhid-ups\"\n\tport = \"auto\"\n\tvendorid = \"051D\"\n" {
		t.Errorf("%q %q", driver, conf)
	}
	for _, s := range []string{"", "Scanning USB bus.\n", "[a]\n\tport = auto\n", "[a]\ndriver = ../../bin/sh\n"} {
		if d, c := section(s); d != "" || c != "" {
			t.Errorf("%q gave %q %q", s, d, c)
		}
	}
}

func TestWords(t *testing.T) {
	for in, want := range map[string][]string{
		`SETINFO ups.status "OB DISCHRG"`:   {"SETINFO", "ups.status", "OB DISCHRG"},
		`SETINFO ups.model "Back \"X\" \\"`: {"SETINFO", "ups.model", `Back "X" \`},
		`SETINFO ups.serial ""`:             {"SETINFO", "ups.serial", ""},
		`DATAOK`:                            {"DATAOK"},
		``:                                  nil,
	} {
		if got := words(in); !reflect.DeepEqual(got, want) {
			t.Errorf("%s: %q", in, got)
		}
	}
}

type house struct {
	*Watcher
	t       *testing.T
	now     time.Time
	offs    int
	notices map[string]notify.Notice
}

func newHouse(t *testing.T) *house {
	d := t.TempDir()
	h := &house{t: t, now: time.Unix(1e9, 0), notices: map[string]notify.Notice{}}
	h.Watcher = &Watcher{Dir: d, Settings: filepath.Join(d, "ups.json"), Log: slog.New(slog.DiscardHandler),
		PowerOff: func(context.Context) error { h.offs++; return nil },
		Raise:    func(n notify.Notice) { h.notices[n.Code] = n },
		Resolve: func(k string) {
			for c, n := range h.notices {
				if n.Key == k {
					delete(h.notices, c)
				}
			}
		},
		Now: func() time.Time { return h.now }, vars: map[string]string{}, notices: make(chan func(), 32)}
	h.heard, h.st = h.now, Status{State: Lost, Since: h.now}
	return h
}

// says the lines and lets d pass; the driver answers all the time.
func (h *house) says(d time.Duration, lines ...string) {
	for _, l := range lines {
		h.hear(l)
	}
	for end := h.now.Add(d); ; h.now = h.now.Add(time.Second) {
		h.hear("PONG")
		h.decide(context.Background())
		if !h.now.Before(end) {
			break
		}
	}
	h.flush()
}

func (h *house) silent(d time.Duration) {
	for end := h.now.Add(d); h.now.Before(end); {
		h.now = h.now.Add(time.Second)
		h.decide(context.Background())
	}
	h.flush()
}

func (h *house) flush() {
	for {
		select {
		case f := <-h.Watcher.notices:
			f()
		default:
			return
		}
	}
}

func (h *house) is(state string, offs int, notices ...string) {
	h.t.Helper()
	st, err := ReadStatus(h.Dir)
	if err != nil || st == nil || st.State != state {
		h.t.Errorf("state %+v %v, not %s", st, err, state)
	}
	if h.offs != offs {
		h.t.Errorf("turned off %d times, not %d", h.offs, offs)
	}
	if len(h.notices) != len(notices) {
		h.t.Errorf("notices %v, not %v", h.notices, notices)
	}
	for _, c := range notices {
		if _, ok := h.notices[c]; !ok {
			h.t.Errorf("no notice %s in %v", c, h.notices)
		}
	}
}

var wall = []string{`SETINFO device.mfr "APC"`, `SETINFO device.model "APC Back-UPS 950"`, `SETINFO battery.charge "100"`, `SETINFO battery.runtime "1500.5"`, `SETINFO ups.load "17"`, `SETINFO ups.status "OL CHRG"`, "DATAOK"}

func TestPowerCut(t *testing.T) {
	h := newHouse(t)
	h.says(time.Second, wall...)
	h.is(Online, 0)
	if st, _ := ReadStatus(h.Dir); st.Model != "APC Back-UPS 950" || *st.Charge != 100 || *st.Runtime != 1500 || *st.Load != 17 {
		t.Errorf("%+v", st)
	}
	// A flicker is no news.
	h.says(5*time.Second, `SETINFO ups.status "OB DISCHRG"`, `SETINFO battery.runtime "0"`)
	h.says(time.Second, `SETINFO ups.status "OL CHRG"`, `SETINFO battery.runtime "1500"`)
	h.is(Online, 0)
	// A cut, and the light comes back.
	h.says(4*time.Minute, `SETINFO ups.status "OB DISCHRG"`, `SETINFO battery.charge "80"`)
	h.is(Battery, 0, notify.CodeUPSBattery)
	h.says(time.Second, `SETINFO ups.status "OL CHRG"`)
	h.is(Online, 0, notify.CodeUPSBack)
	if m := h.notices[notify.CodeUPSBack].Params["minutes"]; m != "4" {
		t.Errorf("%s minutes", m)
	}
	delete(h.notices, notify.CodeUPSBack)
	// A long one.
	h.says(time.Minute, `SETINFO ups.status "OB DISCHRG"`, `SETINFO battery.charge "31"`)
	h.is(Battery, 0, notify.CodeUPSBattery)
	h.says(time.Second, `SETINFO battery.charge "30"`)
	h.is(Low, 1, notify.CodeUPSShutdown)
	if !exists(filepath.Join(h.Dir, "killpower")) {
		t.Error("the UPS would stay on")
	}
	// Light in the last moment: the shutdown goes on, the UPS starts us again.
	h.says(time.Second, `SETINFO ups.status "OL CHRG"`)
	h.is(Low, 1, notify.CodeUPSShutdown)
	h.says(20 * time.Second)
	h.is(Low, 3, notify.CodeUPSShutdown)
}

func TestWhenToTurnOff(t *testing.T) {
	dark := `SETINFO ups.status "OB DISCHRG"`
	for name, c := range map[string]struct {
		charge int
		lines  []string
		off    bool
	}{
		"the alarm of the UPS":          {30, []string{`SETINFO ups.status "OB LB"`}, true},
		"an alarm with light":           {30, []string{`SETINFO ups.status "OL LB CHRG"`}, false},
		"an early limit":                {90, []string{dark, `SETINFO battery.charge "85"`}, true},
		"a late limit":                  {10, []string{dark, `SETINFO battery.charge "20"`}, false},
		"minutes are left":              {10, []string{dark, `SETINFO battery.charge "60"`, `SETINFO battery.runtime "170"`}, true},
		"a runtime that is not known":   {30, []string{dark, `SETINFO battery.runtime "0"`}, false},
		"no numbers, no alarm":          {30, []string{dark, "DELINFO battery.charge", "DELINFO battery.runtime"}, false},
		"nonsense instead of a number":  {30, []string{dark, `SETINFO battery.charge "n/a"`, `SETINFO battery.runtime "-1"`}, false},
		"low charge while the light is": {30, []string{`SETINFO battery.charge "5"`}, false},
	} {
		h := newHouse(t)
		if err := SaveSettings(h.Settings, Settings{Charge: c.charge}); err != nil {
			t.Fatal(err)
		}
		h.says(time.Second, wall...)
		h.says(15*time.Second, c.lines...)
		if (h.offs > 0) != c.off {
			t.Errorf("%s: turned off %d times", name, h.offs)
		}
	}
}

func TestSilence(t *testing.T) {
	h := newHouse(t)
	h.says(time.Second, wall...)
	h.silent(40 * time.Second)
	h.is(Lost, 0, notify.CodeUPSLost)
	h.says(time.Second, "DATAOK")
	h.is(Online, 0)
	// Data that the driver calls old are silence too.
	h.says(40*time.Second, "DATASTALE")
	h.is(Lost, 0, notify.CodeUPSLost)
	h.says(time.Second, "DATAOK")
	h.says(12*time.Second, `SETINFO ups.status "OB DISCHRG"`)
	h.is(Battery, 0, notify.CodeUPSBattery)
	h.silent(29 * time.Second)
	h.is(Battery, 0, notify.CodeUPSBattery)
	h.silent(3 * time.Second)
	h.is(Low, 1, notify.CodeUPSShutdown)
}

func TestOldBattery(t *testing.T) {
	h := newHouse(t)
	h.says(time.Second, append(wall, `SETINFO ups.status "OL RB"`)...)
	h.is(Online, 0, notify.CodeUPSOld)
	h.says(time.Second, `SETINFO ups.status "OL"`)
	h.is(Online, 0)
}

func TestSettings(t *testing.T) {
	p := filepath.Join(t.TempDir(), "ups.json")
	for _, s := range []string{"", "{", `{"shutdown_charge":0}`, `{"shutdown_charge":500}`} {
		if s != "" {
			if err := os.WriteFile(p, []byte(s), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		if got := LoadSettings(p); got.Charge != DefaultCharge {
			t.Errorf("%q: %+v", s, got)
		}
	}
	if SaveSettings(p, Settings{Charge: 5}) == nil {
		t.Error("5 % is too late")
	}
	if err := SaveSettings(p, Settings{Charge: 50}); err != nil || LoadSettings(p).Charge != 50 {
		t.Errorf("%v %+v", err, LoadSettings(p))
	}
}

// A device that is plugged in while the scanner looks is found by the next look.
func TestFindAgain(t *testing.T) {
	scans, devices := 0, 1
	w := &Watcher{OwnConf: "/nonexistent", Log: slog.New(slog.DiscardHandler),
		Devices: func() []string { return make([]string, devices) },
		Scan: func(context.Context) (string, error) {
			if scans++; scans == 1 {
				devices++
				return "", nil
			}
			return "[a]\n\tdriver = \"usbhid-ups\"\n", nil
		}}
	if d, _, err := w.find(context.Background()); d != "usbhid-ups" || err != nil {
		t.Errorf("%q %v after %d scans", d, err, scans)
	}
	w.Scan = func(context.Context) (string, error) { return "Scanning USB bus.\n", nil }
	if d, _, err := w.find(context.Background()); d != "" || err != nil {
		t.Errorf("%q %v", d, err)
	}
}
