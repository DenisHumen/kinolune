// SPDX-License-Identifier: MPL-2.0

package server

import (
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/desktop"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/updproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/ups"
)

// Name, time and language, and the settings of the server in a file
// (DIST-068). A file is made by somebody and may be anything: what it asks
// for is done by the same requests to the helpers as from the pages, each
// with their own checks, never by writing it anywhere.

// machineResponse tells the clock as well: a wrong one is seen only next to
// another one.
type machineResponse struct {
	*privhelper.Machine
	Now time.Time `json:"now"`
}

func (s *Server) machine(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if resp, ok := s.do(w, r, sess, privhelper.Request{Op: privhelper.OpMachine}, false); ok {
		writeJSON(w, http.StatusOK, machineResponse{resp.Machine, s.now().UTC()})
	}
}

func (s *Server) setMachine(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var m privhelper.Machine
	if !readJSON(w, r, &m) {
		return
	}
	if resp, ok := s.do(w, r, sess, privhelper.Request{Op: privhelper.OpMachineSet, Machine: &m}, true); ok {
		writeJSON(w, http.StatusOK, machineResponse{resp.Machine, s.now().UTC()})
	}
}

// settingsVersion of the file. A newer one is refused: half of it would be
// lost without a word.
const settingsVersion = 1

// SettingsFile has no passwords and no keys. People get new passwords, a
// mailbox and the places of copies are connected again by hand.
type SettingsFile struct {
	Version int                 `json:"kinolune_settings"`
	Made    time.Time           `json:"made"`
	OS      string              `json:"os_version,omitempty"`
	Server  *privhelper.Machine `json:"server,omitempty"`
	People  []SettingsPerson    `json:"people,omitempty"`
	Sharing *SettingsSharing    `json:"sharing,omitempty"`
	Folders []folderRequest     `json:"folders,omitempty"`
	// Versions of files: how often and how many.
	Versions []SettingsVersions `json:"versions,omitempty"`
	Notify   *notify.Settings   `json:"notify,omitempty"`
	// Phone: notices went to a phone through ntfy. Whoever knows the address
	// of the topic reads them, so the file does not have it.
	Phone   bool            `json:"phone,omitempty"`
	UPS     *ups.Settings   `json:"ups,omitempty"`
	Updates json.RawMessage `json:"updates,omitempty"`
	// Backups and Apps are told, so that nothing is forgotten; a person
	// connects them again.
	Backups []SettingsBackup `json:"backups,omitempty"`
	Apps    []SettingsApp    `json:"apps,omitempty"`
}

// SettingsPerson is somebody with an account.
type SettingsPerson struct {
	Name     string `json:"name"`
	FullName string `json:"full_name,omitempty"`
	Admin    bool   `json:"admin,omitempty"`
}

// SettingsSharing are the switches of the shares.
type SettingsSharing struct {
	MediaGuestRead bool `json:"media_guest_read"`
	TimeMachine    bool `json:"time_machine"`
}

// SettingsVersions of one part of a pool.
type SettingsVersions struct {
	Pool      string           `json:"pool"`
	Subvolume string           `json:"subvolume"`
	Policy    snapshots.Policy `json:"policy"`
}

// SettingsBackup is where copies went, and when.
type SettingsBackup struct {
	Name  string `json:"name"`
	Kind  string `json:"kind"`
	Every string `json:"every,omitempty"`
	At    string `json:"at,omitempty"`
}

// SettingsApp is an app that ran here.
type SettingsApp struct {
	Title   string `json:"title"`
	Catalog string `json:"catalog,omitempty"`
	Pool    string `json:"pool,omitempty"`
}

// updateSettings are read and written past the pages.
func (s *Server) updateSettings(ctx context.Context, method string, body []byte) ([]byte, error) {
	route, ok, _ := updproxy.Find(method, "/settings")
	if !ok || s.Updates == nil {
		return nil, privhelper.ErrUnavailable
	}
	var rd *bytes.Reader
	if body != nil {
		rd = bytes.NewReader(body)
	}
	var resp *updproxy.Response
	var err error
	if rd == nil {
		resp, err = s.Updates.Do(ctx, route, nil)
	} else {
		resp, err = s.Updates.Do(ctx, route, rd)
	}
	if err != nil {
		return nil, err
	}
	if resp.Status >= 300 {
		return nil, fmt.Errorf("%w: updates: status %d", privhelper.ErrBadRequest, resp.Status)
	}
	return resp.Body, nil
}

// collect the settings. Whatever cannot be read makes the whole fail: a file
// with a hole in it looks like a good one until the day it is needed.
func (s *Server) collect(ctx context.Context) (*SettingsFile, error) {
	f := &SettingsFile{Version: settingsVersion, Made: s.now().UTC().Truncate(time.Second), OS: s.Info.OSVersion}
	get := func(h Accounts, op string) (privhelper.Response, error) {
		if h == nil {
			return privhelper.Response{}, privhelper.ErrUnavailable
		}
		return h.Do(ctx, privhelper.Request{Op: op})
	}
	resp, err := get(s.Accounts, privhelper.OpMachine)
	if err != nil {
		return nil, err
	}
	if f.Server = resp.Machine; f.Server != nil {
		f.Server.Synced = false
	}
	if resp, err = get(s.Accounts, privhelper.OpUsers); err != nil {
		return nil, err
	}
	for _, u := range resp.Users {
		if u.NAS {
			f.People = append(f.People, SettingsPerson{u.Name, u.FullName, u.Admin})
		}
	}
	if resp, err = get(s.Accounts, privhelper.OpSharingGet); err != nil {
		return nil, err
	}
	if st := resp.Settings; st != nil {
		f.Sharing = &SettingsSharing{st.MediaGuestRead, st.TimeMachine()}
		for _, d := range st.Folders {
			f.Folders = append(f.Folders, folderRequest{Name: d.Name, Pool: d.Pool, Everyone: d.Everyone, People: d.People, Trash: d.Trash, Versions: d.Versions})
		}
	}
	if resp, err = get(s.Storage, privhelper.OpSnapshots); err != nil {
		return nil, err
	}
	for _, v := range resp.Snapshots {
		if v.Policy != v.Default {
			f.Versions = append(f.Versions, SettingsVersions{v.Pool, v.Subvolume, v.Policy})
		}
	}
	if resp, err = get(s.Backups, privhelper.OpNotify); err != nil {
		return nil, err
	}
	if resp.Notify != nil {
		n := resp.Notify.Settings // the helper has taken the password out
		f.Phone = n.Ntfy != ""
		n.Ntfy, n.NtfySince = "", time.Time{}
		if n.Mail != nil {
			n.Mail.Password, n.Mail.Since = "", time.Time{}
		}
		f.Notify = &n
	}
	if resp, err = get(s.Backups, privhelper.OpBackups); err != nil {
		return nil, err
	}
	if resp.Backups != nil {
		for _, t := range resp.Backups.Targets {
			f.Backups = append(f.Backups, SettingsBackup{t.Name, t.Kind, t.Every, t.At})
		}
	}
	if resp, err = get(s.Apps, privhelper.OpApps); err != nil {
		return nil, err
	}
	if resp.Apps != nil {
		for _, a := range resp.Apps.Apps {
			f.Apps = append(f.Apps, SettingsApp{a.Title, a.Catalog, a.Pool})
		}
	}
	u := ups.LoadSettings(cmp.Or(s.UPSSettings, ups.SettingsPath))
	f.UPS = &u
	if f.Updates, err = s.updateSettings(ctx, http.MethodGet, nil); err != nil {
		return nil, err
	}
	return f, nil
}

// attachment has the browser save the answer as a file.
func (s *Server) attachment(w http.ResponseWriter, what string, v any) {
	name := strings.Map(func(r rune) rune {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-' {
			return r
		}
		return -1
	}, strings.ToLower(s.hostname()))
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="%s-%s-%s.json"`, cmp.Or(name, "kinolune"), what, s.now().UTC().Format("2006-01-02")))
	w.Header().Set("Content-Type", "application/json")
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	_ = enc.Encode(v)
}

func (s *Server) settingsFile(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	f, err := s.collect(r.Context())
	s.audit(r, sess, "settings_file", err)
	if err != nil {
		s.accountsError(w, r, sess, err)
		return
	}
	s.attachment(w, "settings", f)
}

// Step is what became of one thing of a file or of a reset.
type Step struct {
	// Kind: server, person, sharing, folder, versions, notify, ups, updates,
	// backup, app, ssh.
	Kind string `json:"kind"`
	Name string `json:"name,omitempty"`
	// State: done, already (it was here before and stays as it is), hand (a
	// person has to do it), failed.
	State string `json:"state"`
	// Why: denied, bad_request, not_found, conflict, unavailable, failed;
	// for hand: password, phone, place, app.
	Why    string `json:"why,omitempty"`
	Detail string `json:"detail,omitempty"`
	// Password of a new person, told this once.
	Password string `json:"password,omitempty"`
}

type stepper struct {
	s        *Server
	r        *http.Request
	sess     *auth.Session
	password string
	steps    []Step
}

func (x *stepper) add(kind, name, state, why string) {
	x.steps = append(x.steps, Step{Kind: kind, Name: name, State: state, Why: why})
}

func (x *stepper) result(kind, name string, err error) bool {
	st := Step{Kind: kind, Name: name, State: "done"}
	if err != nil {
		st.State, st.Why, st.Detail = "failed", "failed", err.Error()
		for why, e := range map[string]error{"denied": privhelper.ErrDenied, "bad_request": privhelper.ErrBadRequest, "not_found": privhelper.ErrNotFound,
			"conflict": privhelper.ErrConflict, "unavailable": privhelper.ErrUnavailable} {
			if errors.Is(err, e) {
				st.Why, st.Detail = why, message(err)
			}
		}
	}
	x.steps = append(x.steps, st)
	return err == nil
}

func (x *stepper) ask(h Accounts, req privhelper.Request) (privhelper.Response, error) {
	if h == nil {
		return privhelper.Response{}, privhelper.ErrUnavailable
	}
	req.Actor, req.ActorPassword = x.sess.User, x.password
	resp, err := h.Do(x.r.Context(), req)
	x.s.audit(x.r, x.sess, req.Op, err, "target", req.User+req.Pool)
	return resp, err
}

// passwordRight: password is that of the administrator who asks. It is checked
// before anything is changed, and wrong ones count as at the log-in.
func (s *Server) passwordRight(w http.ResponseWriter, r *http.Request, sess *auth.Session, password string) bool {
	if password == "" {
		writeError(w, http.StatusBadRequest, "bad_request", "admin_password is required")
		return false
	}
	if ok, wait := s.Limiter.Allow(sess.User, peerIP(r)); !ok {
		retryAfter(w, wait)
		writeError(w, http.StatusTooManyRequests, "locked", "too many attempts, try again later")
		return false
	}
	if _, err := s.Verifier.Verify(r.Context(), sess.User, password); err != nil {
		if errors.Is(err, authhelper.ErrDenied) {
			err = privhelper.ErrDenied
		} else {
			err = errors.Join(privhelper.ErrUnavailable, err)
		}
		s.accountsError(w, r, sess, err)
		return false
	}
	s.Limiter.Success(sess.User, peerIP(r))
	return true
}

// newPassword that can be read out to somebody: 60 bits, no letters that
// look alike.
func newPassword() string {
	const letters = "abcdefghjkmnpqrstuvwxyz234567892" // 32: no bias
	b := make([]byte, 12)
	_, _ = rand.Read(b)
	out := make([]byte, 0, 14)
	for i, c := range b {
		if i > 0 && i%4 == 0 {
			out = append(out, '-')
		}
		out = append(out, letters[c%32])
	}
	return string(out)
}

const maxSettingsFile = 1 << 20

// restoreSettings is POST /api/v1/settings-file/restore. What is here already
// is left alone, so it can be done again, for instance after the disks of a
// pool have been connected.
func (s *Server) restoreSettings(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		AdminPassword string          `json:"admin_password"`
		File          json.RawMessage `json:"file"`
	}
	if !readLongJSON(w, r, &req, maxSettingsFile) {
		return
	}
	var f SettingsFile
	if err := json.Unmarshal(req.File, &f); err != nil || f.Version < 1 {
		writeError(w, http.StatusBadRequest, "not_settings", "this is not a file with settings of Kinolune OS")
		return
	}
	if f.Version > settingsVersion {
		writeError(w, http.StatusBadRequest, "newer", "the file is from a newer version, update the system first")
		return
	}
	if len(f.People) > 200 || len(f.Folders) > 200 || len(f.Versions) > 200 {
		writeError(w, http.StatusBadRequest, "not_settings", "too much in the file")
		return
	}
	if !s.passwordRight(w, r, sess, req.AdminPassword) {
		return
	}
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(10 * time.Minute))
	x := &stepper{s: s, r: r, sess: sess, password: req.AdminPassword}
	// To the end even if the page is closed: half of it helps nobody.
	x.r = r.WithContext(context.WithoutCancel(r.Context()))
	x.restore(f)
	writeJSON(w, http.StatusOK, map[string]any{"steps": x.steps})
}

func (x *stepper) restore(f SettingsFile) {
	s := x.s
	people := map[string]bool{}
	resp, err := x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpUsers})
	if err != nil {
		x.result("person", "", err)
	}
	for _, u := range resp.Users {
		people[u.Name] = true
	}
	if err == nil {
		for _, p := range f.People {
			if people[p.Name] {
				x.add("person", p.Name, "already", "")
				continue
			}
			pw := newPassword()
			_, err := x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpUserCreate, User: p.Name, FullName: p.FullName, Password: pw, Admin: &p.Admin})
			if x.result("person", p.Name, err) {
				people[p.Name] = true
				x.steps[len(x.steps)-1].Password = pw
			}
		}
	}
	if f.Sharing != nil {
		_, err := x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpSharingSet, Settings: &samba.Settings{MediaGuestRead: f.Sharing.MediaGuestRead, TimeMachineOff: !f.Sharing.TimeMachine}})
		x.result("sharing", "", err)
	}
	if len(f.Folders) > 0 {
		resp, err := x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpSharingGet})
		if err != nil || resp.Settings == nil {
			x.result("folder", "", cmp.Or(err, error(privhelper.ErrUnavailable)))
		} else {
			for _, q := range f.Folders {
				if slices.ContainsFunc(resp.Settings.Folders, func(d samba.Folder) bool { return strings.EqualFold(d.Name, q.Name) }) {
					x.add("folder", q.Name, "already", "")
					continue
				}
				// Access is for those who exist: nobody is left out for a person who could not be made.
				d := q.folder()
				d.People = map[string]string{}
				for who, may := range q.People {
					if people[who] {
						d.People[who] = may
					}
				}
				// The files are on the pool, as the last system left them.
				_, err := x.ask(s.Storage, privhelper.Request{Op: privhelper.OpFolderCreate, Folder: d, Adopt: true})
				x.result("folder", q.Name, err)
			}
		}
	}
	for _, v := range f.Versions {
		req := privhelper.Request{Op: privhelper.OpSnapshotPolicy}
		req.Pool, req.Subvolume, req.Policy = v.Pool, v.Subvolume, &v.Policy
		_, err := x.ask(s.Storage, req)
		x.result("versions", v.Pool+"/"+v.Subvolume, err)
	}
	if n := f.Notify; n != nil {
		mail := n.Mail
		n.Mail, n.NtfySince = nil, time.Time{}
		resp, err := x.ask(s.Backups, privhelper.Request{Op: privhelper.OpNotify})
		if err == nil && resp.Notify != nil {
			// A mailbox that works here stays.
			if n.Mail = resp.Notify.Settings.Mail; n.Mail != nil {
				mail = nil
			}
			n.Ntfy = cmp.Or(n.Ntfy, resp.Notify.Settings.Ntfy) // a file of an older version has it
			_, err = x.ask(s.Backups, privhelper.Request{Op: privhelper.OpNotifySet, Notify: n})
		}
		x.result("notify", "", err)
		if mail != nil {
			x.add("notify", mail.To, "hand", "password")
		}
		if f.Phone && n.Ntfy == "" {
			x.add("notify", "", "hand", "phone")
		}
	}
	if f.UPS != nil {
		_, err := x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpUPSSet, UPS: f.UPS})
		x.result("ups", "", err)
	}
	if len(f.Updates) > 0 && string(f.Updates) != "null" {
		_, err := s.updateSettings(x.r.Context(), http.MethodPut, f.Updates)
		x.result("updates", "", err)
	}
	for _, b := range f.Backups {
		x.add("backup", b.Name, "hand", "place")
	}
	for _, a := range f.Apps {
		x.add("app", a.Title, "hand", "app")
	}
	// Last: a new name moves the address of this page.
	if m := f.Server; m != nil {
		m.Clock = nil // a file is never the right time
		_, err := x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpMachineSet, Machine: m})
		x.result("server", m.Hostname, err)
	}
}

// reset is POST /api/v1/reset: the server as after the installation. The
// files on the disks stay, and so do the administrator who asks and the name:
// somebody has to be able to log in at the same address.
func (s *Server) reset(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Name          string `json:"name"`
		AdminPassword string `json:"admin_password"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	// People work at this computer: the reset would delete them and let it
	// restart at night. Its server is turned off instead (DIST-062).
	if s.Info.Edition == desktop.Edition {
		writeError(w, http.StatusNotFound, "not_found", "not in this edition")
		return
	}
	if req.Name != s.hostname() {
		writeError(w, http.StatusBadRequest, "wrong_name", "type the name of the server")
		return
	}
	if !s.passwordRight(w, r, sess, req.AdminPassword) {
		return
	}
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(10 * time.Minute))
	x := &stepper{s: s, sess: sess, password: req.AdminPassword, r: r.WithContext(context.WithoutCancel(r.Context()))}
	x.reset()
	writeJSON(w, http.StatusOK, map[string]any{"steps": x.steps})
}

func (x *stepper) reset() {
	s := x.s
	resp, err := x.ask(s.Apps, privhelper.Request{Op: privhelper.OpApps})
	if err != nil {
		x.result("app", "", err)
	} else if resp.Apps != nil {
		for _, a := range resp.Apps.Apps {
			_, err := x.ask(s.Apps, privhelper.Request{Op: privhelper.OpAppRemove, App: &privhelper.AppRequest{ID: a.ID}})
			x.result("app", a.Title, err)
		}
	}
	if resp, err = x.ask(s.Backups, privhelper.Request{Op: privhelper.OpBackups}); err != nil {
		x.result("backup", "", err)
	} else if resp.Backups != nil {
		for _, t := range resp.Backups.Targets {
			_, err := x.ask(s.Backups, privhelper.Request{Op: privhelper.OpBackupDelete, Backup: &privhelper.BackupRequest{ID: t.ID}})
			x.result("backup", t.Name, err)
		}
	}
	if resp, err = x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpSharingGet}); err != nil {
		x.result("folder", "", err)
	} else if resp.Settings != nil {
		for _, d := range resp.Settings.Folders {
			_, err := x.ask(s.Storage, privhelper.Request{Op: privhelper.OpFolderDelete, Folder: &samba.Folder{ID: d.ID}})
			x.result("folder", d.Name, err)
		}
	}
	_, err = x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpSharingSet, Settings: &samba.Settings{}})
	x.result("sharing", "", err)
	if resp, err = x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpUsers}); err != nil {
		x.result("person", "", err)
	}
	for _, u := range resp.Users {
		if u.Name == x.sess.User || !u.NAS {
			continue
		}
		_, err := x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpUserDelete, User: u.Name})
		if x.result("person", u.Name, err) {
			s.Sessions.RevokeUser(u.Name, "")
		}
	}
	if resp, err = x.ask(s.Storage, privhelper.Request{Op: privhelper.OpSnapshots}); err != nil {
		x.result("versions", "", err)
	}
	for _, v := range resp.Snapshots {
		if v.Policy == v.Default {
			continue
		}
		req := privhelper.Request{Op: privhelper.OpSnapshotPolicy}
		req.Pool, req.Subvolume, req.Policy = v.Pool, v.Subvolume, &v.Default
		_, err := x.ask(s.Storage, req)
		x.result("versions", v.Pool+"/"+v.Subvolume, err)
	}
	_, err = x.ask(s.Backups, privhelper.Request{Op: privhelper.OpNotifySet, Notify: &notify.Settings{}})
	x.result("notify", "", err)
	_, err = x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpUPSSet, UPS: &ups.Settings{Charge: ups.DefaultCharge}})
	x.result("ups", "", err)
	// The channel stays: it says which system this is.
	_, err = s.updateSettings(x.r.Context(), http.MethodPut, []byte(`{"auto":"install","window":"03:00-05:00"}`))
	x.result("updates", "", err)
	// The port first, then the server behind it, as in setSSH.
	err = s.Firewall.SetOpening(x.r.Context(), "ssh", false)
	if err == nil {
		off := false
		_, err = x.ask(s.Accounts, privhelper.Request{Op: privhelper.OpSSHSet, Enabled: &off})
	}
	x.result("ssh", "", err)
}
