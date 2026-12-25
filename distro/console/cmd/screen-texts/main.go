// SPDX-License-Identifier: MPL-2.0

// Command screen-texts writes what stands around kinolune-console in a
// terminal (DIST-039): above the ordinary log-in on the server's own screen
// and after a log-in. It runs while the image is built, so the shell scripts
// that show the files need no texts of their own:
//
//	screen-texts /usr/share/kinolune-os/screen
package main

import (
	"log"
	"os"
	"path/filepath"

	"github.com/DenisHumen/kinolune/distro/i18n"
)

// files are the names in usr/libexec/alpha/kinolune-screen and
// etc/profile.d/zz-kinolune-menu.sh.
var files = map[string]string{
	"asked":  "tui.sh.asked",  // a person left the management
	"broken": "tui.sh.broken", // the program does not start
	"down":   "tui.sh.down",   // alpha-admin does not answer
	"hint":   "tui.sh.hint",   // after a log-in
}

func write(dir string) error {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	for _, lang := range i18n.Langs {
		d, _ := i18n.Load(lang)
		for name, key := range files {
			text := d.T(key) + "\n"
			if name != "hint" {
				text = "\n" + text + "\n"
			}
			if err := os.WriteFile(filepath.Join(dir, name+"."+lang), []byte(text), 0o644); err != nil {
				return err
			}
		}
	}
	return nil
}

func main() {
	if len(os.Args) != 2 {
		log.Fatal("usage: screen-texts DIR")
	}
	if err := write(os.Args[1]); err != nil {
		log.Fatal(err)
	}
}
