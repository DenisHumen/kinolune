// SPDX-License-Identifier: MPL-2.0

package server

import (
	"cmp"
	"context"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/hardware"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
)

// The file for whoever helps (DIST-068). It is made of what is known to be
// harmless: versions, states, codes, numbers, models of the hardware. Free text
// is only in the journal of a service that does not run and in the warnings of
// the kernel, and goes through scrub.

type supportFile struct {
	Version  int             `json:"kinolune_support"`
	Made     time.Time       `json:"made"`
	OS       string          `json:"os_version"`
	Kernel   string          `json:"kernel,omitempty"`
	Hardware hardware.Report `json:"hardware"`
	// Warnings of the kernel since the start, the same ones once.
	Warnings []supportWarning `json:"kernel_warnings,omitempty"`
	Services []supportService `json:"services"`
	Pools    []supportPool    `json:"pools"`
	Apps     map[string]int   `json:"apps"` // state → how many
	People   int              `json:"people"`
	Folders  int              `json:"folders"`
	Backups  []supportBackup  `json:"backups"`
	Notices  []supportNotice  `json:"notices"`
	Tasks    []supportTask    `json:"tasks"`
	// Missing: parts that did not answer.
	Missing []string `json:"missing,omitempty"`
}

type supportService struct {
	Unit    string        `json:"unit"`
	Active  string        `json:"active"`
	Sub     string        `json:"sub,omitempty"`
	Journal []supportLine `json:"journal,omitempty"`
}

type supportLine struct {
	Time     time.Time `json:"time"`
	Priority int       `json:"priority"`
	Message  string    `json:"message"`
}

type supportWarning struct {
	First    time.Time `json:"first"`
	Count    int       `json:"count"`
	Priority int       `json:"priority"`
	Message  string    `json:"message"`
}

// maxWarnings: the first ones say why a device did not come up.
const maxWarnings = 200

type supportPool struct {
	State string `json:"state"`
}

type supportBackup struct {
	Kind    string `json:"kind"`
	Every   string `json:"every"`
	Enabled bool   `json:"enabled"`
}

type supportNotice struct {
	Code  string    `json:"code"`
	Level string    `json:"level"`
	Count int       `json:"count"`
	Last  time.Time `json:"last"`
	// Reason of a crash: the last words of the kernel.
	Reason string `json:"reason,omitempty"`
}

type supportTask struct {
	Kind  string    `json:"kind"`
	State string    `json:"state"`
	Start time.Time `json:"start"`
}

var (
	// Order matters: the longer shapes first.
	scrubRE = []struct {
		re *regexp.Regexp
		by string
	}{
		{regexp.MustCompile(`-----BEGIN[^-]*-----[\s\S]*?(-----END[^-]*-----|$)`), "[key]"},
		// name=value and "name": "value" of anything that sounds secret.
		{regexp.MustCompile(`(?i)([a-z0-9_.-]*(?:pass(?:word|wd|phrase)?|secret|token|api[_-]?key|access[_-]?key|recovery[_-]?key|authorization|cookie|credential|private)[a-z0-9_.-]*["']?\s*[:=]\s*)("(?:[^"\\]|\\.)*"|'[^']*'|(?:(?:bearer|basic)\s+)?[^\s,;&}]+)`), "$1[secret]"},
		// Whoever tried to sign in may be nobody of this server, and a password
		// typed in the wrong field stands there too.
		{regexp.MustCompile(`(?i)(\b(?:r|l|e)?user(?:name)?["']?(?:=|:\s*))("(?:[^"\\]|\\.)*"|'[^']*'|[^\s,;&}()]+)`), "$1[name]"},
		{regexp.MustCompile(`(?i)\b((?:invalid|illegal|unknown) user|(?:for|from|by|of) user|password for(?: invalid user)?|user) ("[^"]*"|'[^']*'|[^\s:;,()]+)(\(uid=\d+\))? (from|by|on|at|not|logged|unknown)\b`), "$1 [name]$3 $4"},
		{regexp.MustCompile(`(?i)\b(bearer|basic)\s+[a-z0-9+/=._~-]{6,}`), "$1 [secret]"},
		{regexp.MustCompile(`\b[a-z][a-z0-9+.-]*://[^\s"'<>]+`), "[address]"},
		{regexp.MustCompile(`[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}`), "[mail]"},
		{regexp.MustCompile(`\b(?:[0-9A-Fa-f]{2}[:-]){5,}[0-9A-Fa-f]{2}\b`), "[mac]"},
		{regexp.MustCompile(`\b\d{1,3}(?:\.\d{1,3}){3}\b`), "[ip]"},
		{regexp.MustCompile(`(?i)(?:\b[0-9a-f]{1,4}(?::[0-9a-f]{1,4}){7}\b|(?:\b[0-9a-f]{1,4})?(?::[0-9a-f]{1,4})*::(?:[0-9a-f]{1,4}(?::[0-9a-f]{1,4})*)?(?:%\w+)?)`), "[ip]"},
		// Below these folders are the names of people, films and apps.
		// What the system said at the end stays.
		{regexp.MustCompile(`(?m)/(?:var/)?(?:srv|home|mnt|media|run/media)/[^\n"']*?(: (?:No such file or directory|Permission denied|Read-only file system|No space left on device|Input/output error|Not a directory|Is a directory|File exists|Disk quota exceeded|Stale file handle)[.!]?)?(["'\n]|$)`), "[path]$1$2"},
		// Keys, hashes, numbers of disks.
		{regexp.MustCompile(`\b[A-Za-z0-9+/_-]*\d[A-Za-z0-9+/_=-]{15,}`), "[id]"},
		{regexp.MustCompile(`\b[A-Za-z0-9+/_=-]{32,}`), "[id]"},
	}
)

// firmwareRE is a file of firmware: the one that is missing is the answer, and
// scrub would take its name for an identifier.
var firmwareRE = regexp.MustCompile(`[A-Za-z0-9._/-]+\.(?:bin|fw|ucode|pnvm|hcd|sbin|dat)\b`)

func scrubKernel(line string, names []string) string {
	files := firmwareRE.FindAllString(line, -1)
	parts := firmwareRE.Split(line, -1)
	var b strings.Builder
	for i, p := range parts {
		b.WriteString(scrub(p, names))
		if i < len(files) {
			b.WriteString(files[i])
		}
	}
	return b.String()
}

// kernelWarnings: each one once, with how many times it came.
func kernelWarnings(lines []system.JournalEntry, names []string) []supportWarning {
	var out []supportWarning
	at := map[string]int{}
	for _, l := range lines {
		text := scrubKernel(l.Message, names)
		if i, seen := at[text]; seen {
			out[i].Count++
		} else if len(out) < maxWarnings {
			at[text] = len(out)
			out = append(out, supportWarning{l.Time, 1, l.Priority, text})
		}
	}
	return out
}

// scrub what is somebody's out of a line of a journal. names: of people,
// folders, pools, apps and the server.
func scrub(line string, names []string) string {
	for _, r := range scrubRE {
		line = r.re.ReplaceAllString(line, r.by)
	}
	for _, n := range names {
		line = replaceName(line, n)
	}
	return line
}

// replaceName wherever it stands as a word, in any case.
func replaceName(line, name string) string {
	re, err := regexp.Compile(`(?i)(^|[^\pL\pN])` + regexp.QuoteMeta(name) + `($|[^\pL\pN])`)
	if err != nil {
		return line
	}
	// Twice: two names may share the character between them.
	for range 2 {
		line = re.ReplaceAllString(line, "${1}[name]${2}")
	}
	return line
}

func (s *Server) supportFile(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	f := s.support(r.Context())
	s.audit(r, sess, "support_file", nil)
	s.attachment(w, "support", f)
}

func (s *Server) support(ctx context.Context) supportFile {
	f := supportFile{Version: 1, Made: s.now().UTC().Truncate(time.Second), OS: s.Info.OSVersion, Hardware: hardware.Read(cmp.Or(s.Info.Root, "/")),
		Services: []supportService{}, Pools: []supportPool{}, Apps: map[string]int{}, Backups: []supportBackup{}, Notices: []supportNotice{}, Tasks: []supportTask{}}
	if b, err := os.ReadFile(filepath.Join(cmp.Or(s.Info.ProcRoot, "/proc"), "sys/kernel/osrelease")); err == nil {
		f.Kernel = strings.TrimSpace(string(b))
	}
	names := []string{s.hostname()}
	// known: everything that could be a name is known, or no journal goes in.
	known := true
	get := func(part string, h Accounts, op string) privhelper.Response {
		if h != nil {
			if resp, err := h.Do(ctx, privhelper.Request{Op: op}); err == nil {
				return resp
			}
		}
		f.Missing = append(f.Missing, part)
		known = false
		return privhelper.Response{}
	}
	for _, u := range get("people", s.Accounts, privhelper.OpUsers).Users {
		f.People++
		names = append(append(names, u.Name, u.FullName), strings.Fields(u.FullName)...)
	}
	if st := get("folders", s.Accounts, privhelper.OpSharingGet).Settings; st != nil {
		f.Folders = len(st.Folders)
		for _, d := range st.Folders {
			names = append(names, d.Name, d.Dir)
		}
	}
	for name, h := range get("pools", s.Storage, privhelper.OpPoolStatus).Health {
		f.Pools = append(f.Pools, supportPool{h.State})
		names = append(names, name)
	}
	slices.SortFunc(f.Pools, func(a, b supportPool) int { return strings.Compare(a.State, b.State) })
	if b := get("backups", s.Backups, privhelper.OpBackups).Backups; b != nil {
		for _, t := range b.Targets {
			f.Backups = append(f.Backups, supportBackup{t.Kind, t.Every, t.Enabled})
			names = append(names, t.Name, t.Bucket, t.Prefix, t.Folder)
		}
	}
	if a := get("apps", s.Apps, privhelper.OpApps).Apps; a != nil {
		for _, v := range a.Apps {
			f.Apps[v.Status.State]++
			names = append(names, v.ID, v.Title)
		}
	}
	if s.Notices != nil {
		if list, err := s.Notices.List(); err == nil {
			for _, n := range list {
				reason := ""
				if n.Code == notify.CodeCrashed {
					reason = scrubKernel(n.Params["reason"], nil)
				}
				f.Notices = append(f.Notices, supportNotice{n.Code, n.Level, n.Count, n.Last, reason})
			}
		} else {
			f.Missing = append(f.Missing, "notices")
		}
	}
	if s.Tasks != nil {
		if list, err := s.Tasks.List(); err == nil {
			for _, t := range list[:min(len(list), 200)] {
				f.Tasks = append(f.Tasks, supportTask{t.Kind, t.State, t.Start})
			}
		} else {
			f.Missing = append(f.Missing, "tasks")
		}
	}
	names = slices.DeleteFunc(names, func(n string) bool { return len([]rune(n)) < 2 })
	slices.Sort(names)
	names = slices.Compact(names)
	// Longer first: "Anna Koval" before "Anna".
	slices.SortStableFunc(names, func(a, b string) int { return len(b) - len(a) })
	if known {
		lines, err := s.Services.Kernel(ctx)
		if err != nil {
			f.Missing = append(f.Missing, "kernel")
		}
		f.Warnings = kernelWarnings(lines, names)
	}
	units, err := s.Services.Units(ctx)
	if err != nil {
		f.Missing = append(f.Missing, "services")
	}
	for _, u := range units {
		v := supportService{Unit: u.Name, Active: u.ActiveState, Sub: u.SubState}
		if u.ActiveState == "failed" && known {
			lines, err := s.Services.Journal(ctx, u.Name, 60)
			if err != nil {
				f.Missing = append(f.Missing, "journal")
			}
			for _, l := range lines {
				v.Journal = append(v.Journal, supportLine{l.Time, l.Priority, scrub(l.Message, names)})
			}
		}
		f.Services = append(f.Services, v)
	}
	return f
}
