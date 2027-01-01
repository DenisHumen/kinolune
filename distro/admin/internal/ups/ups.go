// SPDX-License-Identifier: MPL-2.0

// Package ups watches the uninterruptible power supply on the USB port and
// turns the server off in time when the power is out (DIST-076).
//
// The drivers are those of Network UPS Tools (NUT), separate programs. Of NUT
// we use nothing else: its server and monitor are made for many machines on
// a network, and they bring passwords and an open port. A driver tells what
// the UPS says over a Unix socket (docs/sock-protocol.txt of NUT): it is read
// here, and here it is decided when to stop.
//
//	udev or boot → kinolune-ups.service → Watcher.Watch
//	  nut-scanner → /run/kinolune-ups/ups.conf → the driver → status.json
//	  the battery runs low → a notice, `systemctl poweroff`
//	  all files closed → /usr/lib/systemd/system-shutdown/kinolune-ups:
//	    the driver tells the UPS to cut the load and to give power again when
//	    it is back: the server starts by itself
package ups

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Where things are on Kinolune OS.
const (
	RunDir       = "/run/kinolune-ups"
	SettingsPath = "/var/lib/alpha/ups.json"
	// OwnConf: a section of ups.conf for a UPS that is not found by itself,
	// such as one on a serial port.
	OwnConf = "/etc/kinolune/ups.conf"
	// Unit that watches.
	Unit = "kinolune-ups.service"
)

// States.
const (
	Online  = "online"  // power from the wall
	Battery = "battery" // the power is out
	Low     = "low"     // the server is being turned off
	Lost    = "lost"    // the UPS does not answer
)

// Status is what the UPS said last; the numbers are nil if it does not tell.
type Status struct {
	State string `json:"state"`
	Model string `json:"model"`
	// Charge and Load in percent, Runtime in seconds.
	Charge  *int `json:"charge,omitempty"`
	Load    *int `json:"load,omitempty"`
	Runtime *int `json:"runtime,omitempty"`
	// Since: when this state began.
	Since time.Time `json:"since"`
	// BatteryOld: the UPS asks for a new battery.
	BatteryOld bool `json:"battery_old"`
}

// Settings of the owner.
type Settings struct {
	// Charge in percent at which the server is turned off; the UPS's own
	// alarm turns it off in any case.
	Charge int `json:"shutdown_charge"`
}

// Limits of Settings.Charge.
const (
	DefaultCharge = 30
	MinCharge     = 10
	MaxCharge     = 90
)

// Validate the settings.
func (s Settings) Validate() error {
	if s.Charge < MinCharge || s.Charge > MaxCharge {
		return fmt.Errorf("the charge must be from %d to %d percent", MinCharge, MaxCharge)
	}
	return nil
}

// LoadSettings of path, or the defaults: a damaged file must not leave the
// server without protection.
func LoadSettings(path string) Settings {
	s := Settings{Charge: DefaultCharge}
	if b, err := os.ReadFile(path); err == nil {
		got := Settings{}
		if json.Unmarshal(b, &got) == nil && got.Validate() == nil {
			s = got
		}
	}
	return s
}

// SaveSettings to path.
func SaveSettings(path string, s Settings) error {
	if err := s.Validate(); err != nil {
		return err
	}
	return writeJSON(path, s)
}

// ReadStatus of dir; nil: there is no UPS.
func ReadStatus(dir string) (*Status, error) {
	b, err := os.ReadFile(filepath.Join(dir, "status.json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var s Status
	if err := json.Unmarshal(b, &s); err != nil {
		return nil, err
	}
	return &s, nil
}

func writeJSON(path string, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	tmp := path + ".new"
	if err := os.WriteFile(tmp, append(b, '\n'), 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// section is the first UPS of a ups.conf; "" if there is none. The driver and
// its settings keep their lines, the name is ours.
func section(conf string) (driver, text string) {
	var lines []string
	in := false
	for _, l := range strings.Split(conf, "\n") {
		l = strings.TrimSpace(l)
		if strings.HasPrefix(l, "[") {
			if in {
				break
			}
			in = true
			continue
		}
		if !in || l == "" || strings.HasPrefix(l, "#") {
			continue
		}
		if k, v, ok := strings.Cut(l, "="); ok && strings.TrimSpace(k) == "driver" {
			driver = strings.Trim(strings.TrimSpace(v), `"`)
		}
		lines = append(lines, "\t"+l)
	}
	if driver == "" || strings.ContainsAny(driver, "/ ") {
		return "", ""
	}
	return driver, "[ups]\n" + strings.Join(lines, "\n") + "\n"
}

// words splits a line of the driver: words, or text in quotes with \ before
// a quote and a backslash.
func words(line string) []string {
	var out []string
	var b strings.Builder
	quoted, open, esc := false, false, false
	flush := func() {
		if b.Len() > 0 || quoted {
			out = append(out, b.String())
		}
		b.Reset()
		quoted = false
	}
	for _, r := range line {
		switch {
		case esc:
			b.WriteRune(r)
			esc = false
		case r == '\\':
			esc = true
		case r == '"':
			open = !open
			quoted = true
		case r == ' ' && !open:
			flush()
		default:
			b.WriteRune(r)
		}
	}
	flush()
	return out
}

// number of a variable such as "97" or "012.5"; nil if it is none.
func number(s string) *int {
	f, err := strconv.ParseFloat(strings.TrimSpace(s), 64)
	if err != nil || f < 0 || f > 1e8 {
		return nil
	}
	n := int(f)
	return &n
}
