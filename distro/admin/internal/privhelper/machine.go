// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// The name, the clock and the language of this computer (DIST-068).
const (
	OpMachine    = "machine_get"
	OpMachineSet = "machine_set"
)

// Languages the system speaks.
var Languages = []string{"ru", "uk", "en"}

// Machine is what the pages show; in a change an empty field stays as it is.
type Machine struct {
	Hostname string `json:"hostname,omitempty"`
	// Timezone as in the tz database (Europe/Kyiv).
	Timezone string `json:"timezone,omitempty"`
	Language string `json:"language,omitempty"`
	// NetworkTime: the clock is set from the network; Synced: it has been.
	NetworkTime *bool `json:"network_time,omitempty"`
	Synced      bool  `json:"synced,omitempty"`
}

// One name without dots: the address at home is <name>.local.
var hostnameRE = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)

// Check refuses with one of the words name, timezone, language.
func (m Machine) Check() error {
	if m.Hostname != "" && (!hostnameRE.MatchString(m.Hostname) || m.Hostname == "localhost") {
		return errors.New("name")
	}
	if m.Timezone != "" {
		if _, err := time.LoadLocation(m.Timezone); err != nil || m.Timezone == "Local" {
			return errors.New("timezone")
		}
	}
	if m.Language != "" && !slices.Contains(Languages, m.Language) {
		return errors.New("language")
	}
	return nil
}

func (h *Helper) machine(ctx context.Context) (Machine, error) {
	var m Machine
	b, err := os.ReadFile(h.Paths.Hostname)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return m, err
	}
	m.Hostname = strings.TrimSpace(string(b))
	info, err := h.installInfo()
	if err != nil {
		return m, err
	}
	_ = json.Unmarshal(info["language"], &m.Language)
	out, err := h.Run.Run(ctx, "", "timedatectl", "show", "-p", "Timezone", "-p", "NTP", "-p", "NTPSynchronized")
	if err != nil {
		return m, err
	}
	for line := range strings.Lines(out) {
		k, v, _ := strings.Cut(strings.TrimSpace(line), "=")
		switch k {
		case "Timezone":
			m.Timezone = v
		case "NTP":
			on := v == "yes"
			m.NetworkTime = &on
		case "NTPSynchronized":
			m.Synced = v == "yes"
		}
	}
	return m, nil
}

func (h *Helper) setMachine(ctx context.Context, want Machine) error {
	if err := want.Check(); err != nil {
		return fail(CodeBadRequest, "%v", err)
	}
	have, err := h.machine(ctx)
	if err != nil {
		return err
	}
	if want.Timezone != "" && want.Timezone != have.Timezone {
		if _, err := h.Run.Run(ctx, "", "timedatectl", "set-timezone", want.Timezone); err != nil {
			return err
		}
	}
	if on := want.NetworkTime; on != nil && (have.NetworkTime == nil || *on != *have.NetworkTime) {
		word := "false"
		if *on {
			word = "true"
		}
		if _, err := h.Run.Run(ctx, "", "timedatectl", "set-ntp", word); err != nil {
			return err
		}
	}
	renamed := want.Hostname != "" && want.Hostname != have.Hostname
	if renamed {
		if _, err := h.Run.Run(ctx, "", "hostnamectl", "hostname", want.Hostname); err != nil {
			return err
		}
	}
	if renamed || want.Language != "" && want.Language != have.Language {
		info, err := h.installInfo()
		if err != nil {
			return err
		}
		for k, v := range map[string]string{"hostname": want.Hostname, "language": want.Language} {
			if v != "" {
				info[k], _ = json.Marshal(v)
			}
		}
		b, err := json.MarshalIndent(info, "", "  ")
		if err != nil {
			return err
		}
		if err := samba.WriteAtomic(h.Paths.Install, append(b, '\n'), 0o644); err != nil {
			return err
		}
	}
	if renamed {
		// They tell the name to the network and read it only at their start.
		// The computer has its new name already, so this is no error.
		if _, err := h.Run.Run(ctx, "", "systemctl", "try-restart", "avahi-daemon.service", "wsdd.service", "smb.service"); err != nil {
			h.log().Warn("the network still shows the old name", "err", err)
		}
		h.log().Info("renamed", "from", have.Hostname, "to", want.Hostname)
	}
	return nil
}

// installInfo is install.json as it is: what this program does not know stays.
func (h *Helper) installInfo() (map[string]json.RawMessage, error) {
	info := map[string]json.RawMessage{}
	b, err := os.ReadFile(h.Paths.Install)
	if errors.Is(err, fs.ErrNotExist) {
		return info, nil
	} else if err == nil {
		err = json.Unmarshal(b, &info)
	}
	return info, err
}
