// SPDX-License-Identifier: MPL-2.0

//go:build ignore

// Make_app prints the record of an app, for apps-container.sh: the web daemon
// does it in the system.
//
//	make_app NAME POOL        of the catalog
//	make_app - POOL < FILE    of a Compose file, with its problems
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
)

func main() {
	if os.Args[1] == "-" {
		text, err := io.ReadAll(os.Stdin)
		c, err2 := apps.ParseCompose(text, nil)
		if err = errors.Join(err, err2); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		c.App.Pool = os.Args[2]
		_ = json.NewEncoder(os.Stdout).Encode(c)
		return
	}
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
