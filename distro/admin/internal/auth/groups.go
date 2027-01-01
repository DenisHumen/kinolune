// SPDX-License-Identifier: MPL-2.0

package auth

import (
	"os"
	"slices"
	"strconv"
	"strings"
)

// GroupFiles answers "is this user an administrator right now?" from the
// account files, for every request of a session (a user who was deleted or
// lost the rights must not keep using an old session). It reads the files
// itself instead of os/user: the daemon is static (no NSS), and on bootc
// systems groups like wheel may live in /usr/lib/group (nss-altfiles).
type GroupFiles struct {
	Passwd []string // /etc/passwd, /usr/lib/passwd
	Group  []string // /etc/group, /usr/lib/group
}

// DefaultGroupFiles are the files of the OS.
var DefaultGroupFiles = GroupFiles{
	Passwd: []string{"/etc/passwd", "/usr/lib/passwd"},
	Group:  []string{"/etc/group", "/usr/lib/group"},
}

func colonRecords(paths []string) [][]string {
	var out [][]string
	for _, p := range paths {
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		for _, l := range strings.Split(string(b), "\n") {
			if l != "" && !strings.HasPrefix(l, "#") {
				out = append(out, strings.Split(l, ":"))
			}
		}
	}
	return out
}

// Groups returns the names of the groups of user (primary and
// supplementary) and whether the user exists. The first record of a name
// wins, as with nss "files altfiles".
func (f GroupFiles) Groups(user string) ([]string, bool) {
	gid := ""
	for _, r := range colonRecords(f.Passwd) {
		if len(r) > 3 && r[0] == user {
			gid = r[3]
			break
		}
	}
	if gid == "" {
		return nil, false
	}
	seen := map[string]bool{}
	var groups []string
	for _, r := range colonRecords(f.Group) {
		if len(r) < 4 || seen[r[0]] {
			continue
		}
		seen[r[0]] = true
		if r[2] == gid || slices.Contains(strings.Split(r[3], ","), user) {
			groups = append(groups, r[0])
		}
	}
	return groups, true
}

// IsAdminNow reports whether user exists and is in one of adminGroups.
func (f GroupFiles) IsAdminNow(user string, adminGroups []string) bool {
	groups, ok := f.Groups(user)
	return ok && IsAdmin(groups, adminGroups)
}

// Account is a person of this computer with the numbers of their groups.
type Account struct {
	UID, GID int
	Groups   map[string]int
}

// Account looks user up.
func (f GroupFiles) Account(user string) (Account, bool) {
	a := Account{UID: -1, Groups: map[string]int{}}
	gid := ""
	for _, r := range colonRecords(f.Passwd) {
		if len(r) > 3 && r[0] == user {
			uid, err1 := strconv.Atoi(r[2])
			g, err2 := strconv.Atoi(r[3])
			if err1 != nil || err2 != nil {
				return Account{}, false
			}
			a.UID, a.GID, gid = uid, g, r[3]
			break
		}
	}
	if a.UID < 0 {
		return Account{}, false
	}
	seen := map[string]bool{}
	for _, r := range colonRecords(f.Group) {
		if len(r) < 4 || seen[r[0]] {
			continue
		}
		seen[r[0]] = true
		if n, err := strconv.Atoi(r[2]); err == nil && (r[2] == gid || slices.Contains(strings.Split(r[3], ","), user)) {
			a.Groups[r[0]] = n
		}
	}
	return a, true
}

// GroupID is the number of the group name.
func (f GroupFiles) GroupID(name string) (int, bool) {
	for _, r := range colonRecords(f.Group) {
		if len(r) > 3 && r[0] == name {
			n, err := strconv.Atoi(r[2])
			return n, err == nil
		}
	}
	return 0, false
}
