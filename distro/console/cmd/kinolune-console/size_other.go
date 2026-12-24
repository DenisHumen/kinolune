// SPDX-License-Identifier: MPL-2.0

//go:build !linux

package main

import "os"

func askSize(_, _ *os.File) {}
