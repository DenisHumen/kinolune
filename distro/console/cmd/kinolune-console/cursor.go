// SPDX-License-Identifier: MPL-2.0

package main

import (
	"regexp"
	"strconv"
)

var position = regexp.MustCompile(`\x1b\[(\d{1,4});(\d{1,4})R`)

// cursor reads the answer to ESC[6n: the row, then the column.
func cursor(s string) (w, h int, ok bool) {
	m := position.FindStringSubmatch(s)
	if m == nil {
		return 0, 0, false
	}
	h, _ = strconv.Atoi(m[1])
	w, _ = strconv.Atoi(m[2])
	return w, h, w > 0 && h > 0
}
