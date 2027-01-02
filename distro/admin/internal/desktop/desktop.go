// SPDX-License-Identifier: MPL-2.0

// Package desktop is what differs when the admin backend runs in the Desktop
// edition (DIST-062): the computer belongs to people who work at it, and the
// server in it is turned on and off by kinolune-server-switch
// (distro/server-setup), which also shows folders of their homes in Media.
package desktop

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// Edition is the name of this edition in os-release (VARIANT_ID) and in the API.
const Edition = "desktop"

// SettingsPath is written by kinolune-server-switch, for everybody to read.
const SettingsPath = "/var/lib/kinolune-server/settings.json"

// Here says whether this system is the Desktop edition.
func Here() bool { return isDesktop("/usr/lib/os-release") }

func isDesktop(path string) bool {
	b, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	for line := range strings.Lines(string(b)) {
		if v, ok := strings.CutPrefix(strings.TrimSpace(line), "VARIANT_ID="); ok {
			return strings.Trim(v, `"'`) == Edition
		}
	}
	return false
}

// Folder of a person that is shown as Media/<Name> while the server is on.
type Folder struct {
	Name string `json:"name"`
	// Content as the media server has it: video or music.
	Content string `json:"content"`
}

// Folders of the settings at path; none when the server was never turned on.
func Folders(path string) ([]Folder, error) {
	b, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var s struct {
		Folders []Folder `json:"folders"`
	}
	if err := json.Unmarshal(b, &s); err != nil {
		return nil, err
	}
	for _, f := range s.Folders {
		if f.Name == "" || f.Name == "." || f.Name == ".." || filepath.Base(f.Name) != f.Name {
			return nil, errors.New("a folder without a proper name")
		}
	}
	return s.Folders, nil
}
