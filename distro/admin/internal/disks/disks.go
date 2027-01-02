// SPDX-License-Identifier: MPL-2.0

// Package disks is what a person does with one disk of the server (DIST-070):
// its own check, the lamp that shows where it is, the numbers of the bays, a
// disk that waits to take the place of a broken one, and making one empty.
package disks

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

// Dir has udev's links to the disks.
const Dir = "/dev/disk"

// Names of a disk that last: Port is the socket it is in (it stays when
// another disk is put there), ID the disk itself wherever it is. Both are
// links below /dev/disk; "" when udev has none.
type Names struct {
	Port string `json:"port,omitempty"`
	ID   string `json:"id,omitempty"`
}

// Ref names the disk for long: itself, or else the socket.
func (n Names) Ref() string {
	if n.ID != "" {
		return n.ID
	}
	return n.Port
}

var partRE = regexp.MustCompile(`-part\d+$`)

// Of picks the names among all links of a disk (/dev/disk/by-path/…).
func Of(links []string) Names {
	var n Names
	links = slices.Sorted(slices.Values(links))
	rank := func(l string) int {
		for i, p := range []string{"wwn-", "nvme-eui.", "nvme-", "ata-", "scsi-", "virtio-", "usb-", ""} {
			if strings.HasPrefix(l, p) {
				return i
			}
		}
		return 99
	}
	best := 99
	for _, l := range links {
		if partRE.MatchString(l) {
			continue
		}
		if p, ok := strings.CutPrefix(l, Dir+"/by-path/"); ok {
			// A socket for a stick is no bay.
			if n.Port == "" && !strings.Contains(p, "-usb") {
				n.Port = "by-path/" + p
			}
		} else if p, ok := strings.CutPrefix(l, Dir+"/by-id/"); ok && rank(p) < best {
			n.ID, best = "by-id/"+p, rank(p)
		}
	}
	return n
}

// Look finds the names of device in dir (Dir).
func Look(dir, device string) Names {
	var links []string
	for _, kind := range []string{"by-path", "by-id"} {
		all, _ := os.ReadDir(filepath.Join(dir, kind))
		for _, e := range all {
			at := filepath.Join(dir, kind, e.Name())
			if real, err := filepath.EvalSymlinks(at); err == nil && real == device {
				links = append(links, filepath.Join(Dir, kind, e.Name()))
			}
		}
	}
	return Of(links)
}

// Settings are kept by the helper and read by the web daemon.
type Settings struct {
	// Bays: the number a person gave to a socket.
	Bays map[string]int `json:"bays,omitempty"`
	// Spares: disks that take the place of a broken one, by ID.
	Spares []string `json:"spares,omitempty"`
}

// File of the settings.
const File = "/var/lib/alpha/disks.json"

// MaxBay is the highest number of a bay.
const MaxBay = 99

// Load the settings; none yet: empty ones.
func Load(file string) (Settings, error) {
	var s Settings
	b, err := os.ReadFile(file)
	if err == nil {
		err = json.Unmarshal(b, &s)
	} else if errors.Is(err, fs.ErrNotExist) {
		err = nil
	}
	if s.Bays == nil {
		s.Bays = map[string]int{}
	}
	return s, err
}

// SetBay gives the socket a number; 0 takes it away. A number is used once.
func (s *Settings) SetBay(port string, n int) {
	for p, old := range s.Bays {
		if old == n {
			delete(s.Bays, p)
		}
	}
	if n == 0 {
		delete(s.Bays, port)
	} else {
		s.Bays[port] = n
	}
}

// SetSpare marks the disk as one that waits, or not.
func (s *Settings) SetSpare(id string, on bool) {
	s.Spares = slices.DeleteFunc(s.Spares, func(x string) bool { return x == id })
	if on {
		s.Spares = append(s.Spares, id)
	}
}
