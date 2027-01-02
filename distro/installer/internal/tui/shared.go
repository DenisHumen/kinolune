// SPDX-License-Identifier: MPL-2.0

package tui

import (
	"encoding/json"
	"errors"
	"strings"

	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
	"github.com/DenisHumen/kinolune/distro/installer/internal/disks"
	"github.com/DenisHumen/kinolune/distro/installer/internal/install"
)

// What the screens and the web page (internal/web, DIST-021) have in common:
// one set of texts, one list of disks, one set of rules.

// ErrBusy: the other console, or the web page, is installing now.
var ErrBusy = errors.New("an installation is already running on another console")

// Texts are all texts of the installer in lang ("uk", "en", "ru") for an
// edition, not filled in.
func Texts(lang, edition string) map[string]string {
	i, out := langIndex(lang), make(map[string]string, len(texts))
	for k := range texts {
		if !strings.HasSuffix(k, desktopSuffix) {
			out[k] = trEdition(i, edition, k)
		}
	}
	return out
}

// Units writes a size the way lang does: "1,4 ГБ".
func Units(lang, size string) string { return units(langIndex(lang), size) }

// FindingText says what is on a disk.
func FindingText(lang string, f disks.Finding) string { return findingText(langIndex(lang), f) }

// Blocked is a disk the system cannot be installed to, and why.
type Blocked struct {
	Disk   disks.Disk
	Reason string
}

// SplitDisks sorts the disks into those that are offered and those that are not.
func SplitDisks(lang string, all []disks.Disk) (cands []disks.Disk, blocked []Blocked) {
	c, b := splitDisks(langIndex(lang), all)
	for _, x := range b {
		blocked = append(blocked, Blocked{x.disk, x.reason})
	}
	return c, blocked
}

func splitDisks(lang int, all []disks.Disk) (cands []disks.Disk, blocked []blockedDisk) {
	for _, d := range all {
		if d.Excluded {
			blocked = append(blocked, blockedDisk{d, excludeText(lang, d)})
			continue
		}
		if _, err := install.ResolveTarget(d.Path, all, nil); err != nil {
			reason := err.Error()
			for _, f := range d.Findings {
				if f.Kind == disks.FindingMounted {
					reason = tr(lang, "excl.mounted", f.Device, f.Detail)
					break
				}
			}
			blocked = append(blocked, blockedDisk{d, reason})
			continue
		}
		cands = append(cands, d)
	}
	return cands, blocked
}

// Steps of the form, as Check names them.
var checkSteps = map[string]screen{"layout": scrLayout, "host": scrHost, "user": scrUser, "desk": scrDesk, "net": scrNet}

// Check says what is wrong with the answers, by step (layout, host, user,
// password, desk, net), with the rules of the answer file; "other" is what no step
// asks. password and again are the password as it was typed twice.
func Check(lang string, a *answers.Answers, target *disks.Disk, password, again string) map[string]string {
	i, out := langIndex(lang), map[string]string{}
	for name, s := range checkSteps {
		if _, msg := checkAnswers(i, s, a, target); msg != "" {
			out[name] = msg
		}
	}
	if msg := passwordError(i, a, password, again); msg != "" {
		out["password"] = msg
	}
	if len(out) == 0 {
		f := cloneAnswers(a)
		f.ApplyDefaults()
		if err := f.Validate(); err != nil {
			out["other"] = tr(i, "err.invalid", strings.ReplaceAll(err.Error(), "\n", "; "))
		}
	}
	return out
}

// passwordError: empty twice keeps the hash of the answer file.
func passwordError(lang int, a *answers.Answers, password, again string) string {
	switch {
	case password == "" && again == "" && a.User.PasswordHash != "":
	case len([]rune(password)) < MinPasswordLen:
		return tr(lang, "err.pw_short", MinPasswordLen)
	case password != again:
		return tr(lang, "err.pw_mismatch")
	}
	return ""
}

// checkAnswers: what is wrong on screen s, and in which field.
func checkAnswers(lang int, s screen, in *answers.Answers, target *disks.Disk) (field, msg string) {
	a := cloneAnswers(in)
	a.ApplyDefaults()
	if err := a.Validate(); err != nil {
		for _, line := range strings.Split(err.Error(), "\n") {
			for _, r := range fieldRules[s] {
				if strings.HasPrefix(line, r.prefix) {
					switch r.key {
					case "err.root_size":
						return r.field, tr(lang, r.key, answers.MinRootSizeGiB)
					case "err.network":
						return r.field, tr(lang, r.key, line)
					case "err.user":
						if answers.ReservedUser(a.User.Name) {
							return r.field, tr(lang, "err.user_taken")
						}
					}
					return r.field, tr(lang, r.key)
				}
			}
		}
	}
	if s == scrLayout && target != nil {
		if _, err := install.PlanLayout(target.Path, target.Size, a.Disk); err != nil {
			return "root", tr(lang, "err.layout", err.Error())
		}
	}
	return "", ""
}

// AnswerFile is the answer file for a repeat installation: what the person
// entered, with the yescrypt hash instead of the password when there is one.
func AnswerFile(raw *answers.Answers, hash string) (data []byte, hashed bool) {
	a := cloneAnswers(raw)
	if hash != "" {
		a.User.Password, a.User.PasswordHash = "", hash
	}
	b, _ := json.MarshalIndent(a, "", "  ")
	return append(b, '\n'), a.User.Password == ""
}

// WebState is what the web page tells the screens (web.Options.StateFile).
type WebState struct {
	PIN   string `json:"pin"`
	Phase string `json:"phase"`
	// Addresses of this computer on the network; the screens find them out.
	Addresses []string `json:"-"`
}
