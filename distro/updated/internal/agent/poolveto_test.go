// SPDX-License-Identifier: MPL-2.0

package agent

import (
	"context"
	"os/exec"
	"testing"
)

func TestPoolVeto(t *testing.T) {
	if _, err := exec.LookPath("sh"); err != nil {
		t.Skip("no sh")
	}
	for name, tc := range map[string]struct {
		cmd    []string
		busy   bool
		reason string
		fails  bool
	}{
		"nothing to wait for": {[]string{"sh", "-c", ""}, false, "", false},
		"a disk is replaced":  {[]string{"sh", "-c", "echo pool mirror: rebuilding"}, true, "pool mirror: rebuilding", false},
		"does not know":       {[]string{"sh", "-c", "exit 1"}, false, "", true},
		"no pools here":       {[]string{"/nonexistent/alpha-notify", "busy"}, false, "", false},
	} {
		busy, reason, err := PoolVeto{Command: tc.cmd}.Busy(context.Background())
		if busy != tc.busy || reason != tc.reason || (err != nil) != tc.fails {
			t.Errorf("%s: %v %q %v", name, busy, reason, err)
		}
	}
}
