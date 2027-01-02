// SPDX-License-Identifier: MPL-2.0

package install

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
)

// What only the Desktop edition gets (DIST-042, step 9 of its ADR).

// desktopGroup: kinolune-session-user signs in its first member.
const desktopGroup = "kinolune"

// startFile is what kinolune-session reads, below the home directory.
const startFile = ".local/state/kinolune-session/boot"

// fstabRoot hides / from the devices of the file manager: it is the read-only image of
// the system, always full, and had no name there, only a red bar (BUG-934).
const fstabRoot = "# The system itself is not a disk for the file manager\ncomposefs / overlay ro,x-gvfs-hide 0 0\n"

// groups are the groups of the first user.
func (in *Installer) groups() []string {
	if in.Answers.Desktop() {
		return []string{"wheel", desktopGroup}
	}
	return []string{"wheel"}
}

// checkPayload compares the image on the medium with the edition, before
// anything is written. A repository of somebody's own says nothing.
func (in *Installer) checkPayload(version string) error {
	for _, line := range strings.Split(version, "\n") {
		repo, ok := strings.CutPrefix(strings.TrimSpace(line), "ALPHA_IMAGE_REPO=")
		if !ok {
			continue
		}
		for _, other := range []string{answers.EditionServer, answers.EditionDesktop} {
			if repo == answers.ImageRepo(other) && other != in.Answers.Edition {
				return fmt.Errorf("the image on this medium is the edition %q, not %q", other, in.Answers.Edition)
			}
		}
	}
	return nil
}

// writeDesktop sets the language and the time zone of
// the system. Returns the files to relabel.
func (in *Installer) writeDesktop(etc string) ([]string, error) {
	a := in.Answers
	locale := answers.Locale(a.Language)
	in.step("Language %s, time zone %s, keyboard %s", locale, a.Timezone, a.Keyboard)
	lc := filepath.Join(etc, "locale.conf")
	if err := os.WriteFile(lc, []byte("LANG="+locale+"\n"), 0o644); err != nil {
		return nil, err
	}
	// Relative, as systemd-timedated writes it.
	tz := filepath.Join(etc, "localtime")
	if err := os.Remove(tz); err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	if err := os.Symlink("../usr/share/zoneinfo/"+a.Timezone, tz); err != nil {
		return nil, err
	}
	return []string{lc, tz}, nil
}

// writeDesktopHome leaves the choices that belong to the user: what opens at
// the start and the keyboard layouts of Plasma. The caller gives the files to
// the user.
func (in *Installer) writeDesktopHome(home string) error {
	a := in.Answers
	files := map[string]string{startFile: a.Start + "\n"}
	if strings.Contains(a.Keyboard, ",") {
		n := strings.Count(a.Keyboard, ",")
		files[".config/kxkbrc"] = fmt.Sprintf("[Layout]\nDisplayNames=%s\nLayoutList=%s\nOptions=grp:alt_shift_toggle\n"+
			"ResetOldOptions=true\nUse=true\nVariantList=%s\n", strings.Repeat(",", n), a.Keyboard, strings.Repeat(",", n))
	} else {
		files[".config/kxkbrc"] = fmt.Sprintf("[Layout]\nLayoutList=%s\nUse=true\n", a.Keyboard)
	}
	for name, text := range files {
		p := filepath.Join(home, name)
		if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
			return err
		}
		if err := os.WriteFile(p, []byte(text), 0o600); err != nil {
			return err
		}
	}
	return nil
}

// ensureGroup adds a system group to path when neither file has it. ids are
// the numbers already taken in the image.
func ensureGroup(path, fallback, name string, ids map[int]bool) error {
	for _, f := range []string{path, fallback} {
		recs, err := readColon(f)
		if err != nil {
			return err
		}
		for _, r := range recs {
			if r[0] == name {
				return nil
			}
		}
	}
	id := 999 // as systemd-sysusers: from the top
	for ids[id] {
		id--
	}
	return appendFile(path, fmt.Sprintf("%s:x:%d:\n", name, id), 0o644)
}
