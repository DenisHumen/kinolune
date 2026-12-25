// SPDX-License-Identifier: MPL-2.0

//go:build linux

package storage

import (
	"context"
	"os"
	"os/exec"
	"strings"
	"testing"
)

type realRun struct{}

func (realRun) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Stdin = strings.NewReader(stdin)
	out, err := cmd.CombinedOutput()
	return string(out), err
}

// TestReplaceOnRealBtrfs starts a replacement and ends, as the helper of the
// admin page does; distro/admin/tests/replace-container.sh runs it as a unit
// under systemd and then looks whether the pool becomes whole.
// ALPHA_REPLACE_TEST: "<folder with the pools and units> <uuid> <new disk>".
func TestReplaceOnRealBtrfs(t *testing.T) {
	env := strings.Fields(os.Getenv("ALPHA_REPLACE_TEST"))
	if len(env) != 3 {
		t.Skip("ALPHA_REPLACE_TEST is not set")
	}
	p := Paths{Pools: env[0] + "/pools", Media: env[0] + "/media", Units: env[0] + "/units"}
	c := &Creator{Run: realRun{}, Paths: p}
	addPool(t, p, "mirror", env[1])
	if h := Status(context.Background(), c.Run, p, "mirror", nil); h.State != HealthDegraded {
		t.Fatalf("before: %+v", h)
	}
	if err := c.Replace(context.Background(), "mirror", Disk{Path: env[2]}); err != nil {
		t.Fatal(err)
	}
	h := Status(context.Background(), c.Run, p, "mirror", nil)
	if h.State != HealthRebuilding && h.State != HealthOK {
		t.Fatalf("after: %+v", h)
	}
}

// TestStatusOnRealBtrfs prints the state for the script.
func TestStatusOnRealBtrfs(t *testing.T) {
	env := strings.Fields(os.Getenv("ALPHA_REPLACE_TEST"))
	if len(env) != 3 {
		t.Skip("ALPHA_REPLACE_TEST is not set")
	}
	p := Paths{Pools: env[0] + "/pools", Media: env[0] + "/media", Units: env[0] + "/units"}
	h := Status(context.Background(), realRun{}, p, "mirror", nil)
	t.Logf("%+v", h)
	t.Logf("STATE=%s INTERRUPTED=%v MEMBERS=%d", h.State, h.Interrupted, len(h.Members))
}
