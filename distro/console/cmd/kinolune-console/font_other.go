// SPDX-License-Identifier: MPL-2.0

//go:build !linux

package main

import "os"

func textSize(*os.File) (next, keep func() bool) { return nil, nil }
