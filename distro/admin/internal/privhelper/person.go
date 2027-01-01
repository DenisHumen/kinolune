// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"encoding/json"
	"maps"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// The page of a person (DIST-075).
const (
	OpUserFolders = "user_folders" // User, Access
	OpUserSMB     = "user_smb"     // User: the computers connected to the shared folders
	OpUserSMBEnd  = "user_smb_end" // User: ends these connections
)

// SMBClient is a computer connected to the shared folders.
type SMBClient struct {
	User string `json:"user"`
	// Addr and Name: as the client calls itself; Name may be empty.
	Addr string `json:"addr"`
	Name string `json:"name,omitempty"`
	// Since the first folder was opened; nil when none is.
	Since *time.Time `json:"since,omitempty"`
	// Folders it has open.
	Folders []string `json:"folders"`
}

// checkAccess refuses a folder that is not there and one that is on its way
// to another pool, before anything is changed.
func checkAccess(s samba.Settings, access map[string]string) error {
	for id, a := range access {
		if !slices.Contains([]string{"", samba.None, samba.Read, samba.Write}, a) {
			return fail(CodeBadRequest, "access: none, read, write or empty")
		}
		i := slices.IndexFunc(s.Folders, func(f samba.Folder) bool { return f.ID == id })
		if i < 0 {
			return fail(CodeNotFound, "no such folder")
		}
		if s.Folders[i].MoveTo != "" {
			return fail(CodeConflict, "moving")
		}
	}
	return nil
}

// setAccess gives user what access says, by the id of a folder; empty is
// "like everybody". Folders it does not name stay. Under the users lock.
func (h *Helper) setAccess(ctx context.Context, user string, access map[string]string) error {
	old, err := samba.LoadSettings(h.Paths.Settings)
	if err != nil {
		return err
	}
	if err := checkAccess(old, access); err != nil {
		return err
	}
	s := old
	s.Folders = slices.Clone(old.Folders)
	changed := false
	for i, f := range s.Folders {
		a, named := access[f.ID]
		if !named || f.People[user] == a {
			continue
		}
		people := maps.Clone(f.People)
		if people == nil {
			people = map[string]string{}
		}
		if delete(people, user); a != "" {
			people[user] = a
		}
		s.Folders[i].People, changed = people, true
		if err := h.checkFolder(s, s.Folders[i]); err != nil {
			return err
		}
	}
	if !changed {
		return nil
	}
	if err := h.applySharing(ctx, old, s); err != nil {
		return err
	}
	// What is open now was opened under the old rules. The computers of this
	// person connect again by themselves, nobody else notices.
	h.killSessions(ctx, user)
	return nil
}

func (h *Helper) userFolders(ctx context.Context, req Request) (Response, error) {
	var s samba.Settings
	err := h.locked(func() (err error) {
		if _, _, _, err := h.human(req.User); err != nil {
			return err
		}
		if err := h.setAccess(ctx, req.User, req.Access); err != nil {
			return err
		}
		s, err = samba.LoadSettings(h.Paths.Settings)
		return err
	})
	if err != nil {
		return Response{}, err
	}
	return Response{Settings: &s, FolderStates: h.folderStates(s)}, nil
}

// smbClients reads who is connected from smbstatus; no smbd is nobody.
func (h *Helper) smbClients(ctx context.Context, user string) []SMBClient {
	out := []SMBClient{}
	var sessions struct {
		Sessions map[string]struct {
			Username string `json:"username"`
			Machine  string `json:"remote_machine"`
			Host     string `json:"hostname"`
		} `json:"sessions"`
	}
	text, err := h.Run.Run(ctx, "", "smbstatus", "--brief", "--json")
	if err != nil || json.Unmarshal([]byte(text), &sessions) != nil {
		return out
	}
	var shares struct {
		Tcons map[string]struct {
			Service string `json:"service"`
			Session string `json:"session_id"`
			At      string `json:"connected_at"`
		} `json:"tcons"`
	}
	if text, err := h.Run.Run(ctx, "", "smbstatus", "--shares", "--json"); err == nil {
		_ = json.Unmarshal([]byte(text), &shares)
	}
	for id, s := range sessions.Sessions {
		name := s.Username
		if _, after, ok := strings.Cut(name, "\\"); ok {
			name = after
		}
		if !strings.EqualFold(name, user) {
			continue
		}
		c := SMBClient{User: user, Addr: smbAddr(s.Host), Name: s.Machine, Folders: []string{}}
		if c.Addr == "" {
			c.Addr = s.Machine
		}
		if c.Name == c.Addr {
			c.Name = ""
		}
		for _, t := range shares.Tcons {
			if t.Session != id {
				continue
			}
			if at, err := time.Parse(time.RFC3339, t.At); err == nil && (c.Since == nil || at.Before(*c.Since)) {
				at = at.UTC().Truncate(time.Second)
				c.Since = &at
			}
			if !strings.HasSuffix(t.Service, "$") && !slices.Contains(c.Folders, t.Service) {
				c.Folders = append(c.Folders, t.Service)
			}
		}
		slices.Sort(c.Folders)
		out = append(out, c)
	}
	slices.SortFunc(out, func(a, b SMBClient) int { return strings.Compare(a.Addr+a.Name, b.Addr+b.Name) })
	return out
}

// smbAddr takes the address out of "ipv4:192.168.1.5:50432".
func smbAddr(s string) string {
	kind, rest, ok := strings.Cut(s, ":")
	if !ok || (kind != "ipv4" && kind != "ipv6") {
		return ""
	}
	if i := strings.LastIndexByte(rest, ':'); i > 0 {
		rest = rest[:i]
	}
	return strings.Trim(rest, "[]")
}

func (h *Helper) smbOp(ctx context.Context, req Request) (Response, error) {
	if _, _, _, err := h.human(req.User); err != nil {
		return Response{}, err
	}
	if req.Op == OpUserSMBEnd {
		h.killSessions(ctx, req.User)
		return Response{}, nil
	}
	return Response{SMB: h.smbClients(ctx, req.User)}, nil
}
