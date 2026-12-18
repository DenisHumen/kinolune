// SPDX-License-Identifier: MPL-2.0

package api

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
)

// Pkcheck asks polkit with pkcheck(1) about the peer process. The process
// is named by pid, start time and uid, so a pid reused by another program
// does not inherit the answer. No interaction: a rule that would ask for a
// password counts as "no".
type Pkcheck struct {
	// Path of pkcheck; default /usr/bin/pkcheck.
	Path string
	// Action id; default SessionAction.
	Action string
	// Proc is the procfs root; default /proc.
	Proc string
}

// Allowed implements Authorizer.
func (p Pkcheck) Allowed(ctx context.Context, c Cred) (bool, error) {
	if c.PID <= 0 {
		return false, errors.New("peer pid unknown")
	}
	start, err := startTime(p.proc(), int(c.PID))
	if err != nil {
		return false, err
	}
	path, action := p.Path, p.Action
	if path == "" {
		path = "/usr/bin/pkcheck"
	}
	if action == "" {
		action = SessionAction
	}
	subject := fmt.Sprintf("%d,%d,%d", c.PID, start, c.UID)
	out, err := exec.CommandContext(ctx, path, "--action-id", action, "--process", subject).CombinedOutput()
	if err == nil {
		return true, nil
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		// 1: not authorized, 2: a password would be needed, 3: dismissed.
		if code := ee.ExitCode(); code >= 1 && code <= 3 {
			return false, nil
		}
	}
	return false, fmt.Errorf("pkcheck: %w: %s", err, strings.TrimSpace(string(out)))
}

func (p Pkcheck) proc() string {
	if p.Proc == "" {
		return "/proc"
	}
	return p.Proc
}

// startTime is field 22 of /proc/<pid>/stat (clock ticks since boot).
func startTime(proc string, pid int) (uint64, error) {
	b, err := os.ReadFile(fmt.Sprintf("%s/%d/stat", proc, pid))
	if err != nil {
		return 0, err
	}
	// The command name (field 2) is in parentheses and may hold spaces.
	s := string(b)
	i := strings.LastIndexByte(s, ')')
	if i < 0 {
		return 0, errors.New("stat: no command name")
	}
	f := strings.Fields(s[i+1:])
	// f[0] is field 3 (state); field 22 is f[19].
	if len(f) < 20 {
		return 0, errors.New("stat: too few fields")
	}
	return strconv.ParseUint(f[19], 10, 64)
}
