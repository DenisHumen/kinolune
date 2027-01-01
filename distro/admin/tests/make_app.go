// SPDX-License-Identifier: MPL-2.0

//go:build ignore

// Make_app prints the record of an app of the catalog, for apps-container.sh:
// the web daemon does it in the system.
package main

import (
	"encoding/json"
	"fmt"
	"os"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
)

func main() {
	e, err := apps.Find(os.Args[1])
	if err == nil {
		var c apps.Composed
		if c, err = e.Make(map[string]string{}, 0); err == nil {
			c.App.Pool = os.Args[2]
			err = json.NewEncoder(os.Stdout).Encode(c.App)
		}
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
