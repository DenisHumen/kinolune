// SPDX-License-Identifier: MPL-2.0

//go:build linux

package storage

import (
	"context"
	"errors"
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
	p := Paths{Pools: env[0] + "/pools", Media: env[0] + "/media", Units: env[0] + "/units", Checks: env[0] + "/checks"}
	c := &Creator{Run: realRun{}, Paths: p}
	addPool(t, p, "mirror", env[1])
	addFolders(t, p, "mirror", env[1])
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
	p := Paths{Pools: env[0] + "/pools", Media: env[0] + "/media", Units: env[0] + "/units", Checks: env[0] + "/checks"}
	h := Status(context.Background(), realRun{}, p, "mirror", nil)
	t.Logf("%+v", h)
	t.Logf("STATE=%s INTERRUPTED=%v MEMBERS=%d", h.State, h.Interrupted, len(h.Members))
	t.Logf("READONLY=%v", h.ReadOnly)
}

// TestPoolScriptRefuses runs the script of the unit on wrong pools; nothing may
// be changed. ALPHA_REFUSE_TEST: "<mounted pool> <its uuid> <mounted at /sysroot too> <its uuid> <new disk>".
func TestPoolScriptRefuses(t *testing.T) {
	env := strings.Fields(os.Getenv("ALPHA_REFUSE_TEST"))
	if len(env) != 5 {
		t.Skip("ALPHA_REFUSE_TEST is not set")
	}
	pool, uuid, system, systemUUID, disk := env[0], env[1], env[2], env[3], env[4]
	x := func(uuid string) Pool { return Pool{UUID: uuid, Layout: "btrfs raid1/raid1"} }
	for _, tc := range []struct {
		name, mnt, uuid, devid, want string
	}{
		{"a folder, not a mount", pool + "/folder", uuid, "1", "is not mounted"},
		{"another filesystem", pool, systemUUID, "1", "is not the pool"},
		{"the filesystem of the system", system, systemUUID, "1", "is the filesystem of /sysroot"},
		{"a disk the pool has not", pool, uuid, "9", "has no disk 9"},
		{"no uuid", pool, "", "1", "is unknown"},
		{"no folder", pool + "/nothing", uuid, "1", "no folder"},
		{"a second copy in a folder", pool + "/folder", uuid, "", "is not mounted"},
		{"room in the filesystem of the system", system, systemUUID, "room", "is the filesystem of /sysroot"},
		{"room in a folder", pool + "/folder", uuid, "room", "is not mounted"},
	} {
		args := poolCommand(x(tc.uuid), tc.mnt)
		if tc.devid == "room" {
			args = []string{"sh", "-c", reserveScript, "kinolune-pool", tc.mnt, tc.uuid, "raid1"}
		} else if tc.devid != "" {
			args = poolCommand(x(tc.uuid), tc.mnt, tc.devid, disk)
		}
		out, err := realRun{}.Run(context.Background(), "", args[0], args[1:]...)
		if err == nil || !strings.Contains(out, "refused, nothing was changed") || !strings.Contains(out, tc.want) {
			t.Errorf("%s: %v: %s", tc.name, err, out)
		}
	}
}

// TestKeepMountedOnRealSystemd runs KeepMounted for the script.
func TestKeepMountedOnRealSystemd(t *testing.T) {
	env := os.Getenv("ALPHA_MOUNTS_TEST")
	if env == "" {
		t.Skip("ALPHA_MOUNTS_TEST is not set")
	}
	p := Paths{Pools: env + "/pools", Media: env + "/media", Units: "/run/systemd/system", Checks: env + "/checks"}
	if err := KeepMounted(context.Background(), realRun{}, p, true); err != nil {
		t.Fatal(err)
	}
}

// TestReserveOnRealBtrfs takes the room in the pool, as alpha-notify does.
// ALPHA_RESERVE_TEST: "<folder with the pools and units> <uuid> <ok or full>".
func TestReserveOnRealBtrfs(t *testing.T) {
	env := strings.Fields(os.Getenv("ALPHA_RESERVE_TEST"))
	if len(env) != 3 {
		t.Skip("ALPHA_RESERVE_TEST is not set")
	}
	p := Paths{Pools: env[0] + "/pools", Media: env[0] + "/media", Units: env[0] + "/units"}
	addPool(t, p, "mirror", env[1])
	err := Reserve(context.Background(), realRun{}, p, "mirror")
	if full := errors.Is(err, ErrNoReserve); full != (env[2] == "full") || err != nil && !full {
		t.Fatal(err)
	}
}
