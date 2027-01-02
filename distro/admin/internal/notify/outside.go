// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"net/mail"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

// Where notices go besides the page (DIST-073): a letter and an ntfy topic.
const (
	ByMail = "mail"
	ByNtfy = "ntfy"
)

// Topics a person can turn off. What concerns the disks is always told: the
// files depend on it.
const (
	AboutDisks  = "disks"
	AboutCopies = "copies"
	AboutSpace  = "space"
	AboutPower  = "power"
)

// Topics that may be turned off.
var Topics = []string{AboutCopies, AboutSpace, AboutPower}

// Settings is /etc/alpha/notify.json. Only root reads it: it has a password.
type Settings struct {
	Ntfy string `json:"ntfy_url,omitempty"`
	// NtfySince, Mail.Since: what happened before is not told.
	NtfySince time.Time `json:"ntfy_since,omitzero"`
	Mail      *Mail     `json:"mail,omitempty"`
	// Off: topics nobody wants to hear of.
	Off   []string `json:"off,omitempty"`
	Quiet *Quiet   `json:"quiet,omitempty"`
}

// Mail is the mailbox letters are sent from, and where they go.
type Mail struct {
	To       string    `json:"to"`
	Host     string    `json:"host"`
	Port     int       `json:"port"`
	User     string    `json:"user"`
	Password string    `json:"password,omitempty"`
	Since    time.Time `json:"since,omitzero"`
}

// Quiet hours, by the clock of the server. What is wrong with files is told
// all the same, the rest waits for the morning.
type Quiet struct {
	From string `json:"from"` // 23:00
	To   string `json:"to"`   // 08:00
}

// SettingsPath of Settings, SentPath of what has gone out.
const (
	SettingsPath = "/etc/alpha/notify.json"
	SentPath     = "/var/lib/alpha/notify-sent.json"
)

// LoadSettings; none yet: empty ones.
func LoadSettings(path string) (Settings, error) {
	var s Settings
	b, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	} else if err == nil {
		err = json.Unmarshal(b, &s)
	}
	return s, err
}

var hostRE = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$`)

// Check s; the error is a short code: mail_to, mail_host, mail_user,
// mail_password, ntfy, quiet, topic.
func (s Settings) Check() error {
	if m := s.Mail; m != nil {
		switch a, err := mail.ParseAddress(m.To); {
		case err != nil || a.Address != m.To:
			return errors.New("mail_to")
		case !hostRE.MatchString(m.Host) || m.Port < 1 || m.Port > 65535:
			return errors.New("mail_host")
		case m.User == "" || len(m.User) > 254 || strings.ContainsFunc(m.User, control):
			return errors.New("mail_user")
		case m.Password == "" || len(m.Password) > 1024 || strings.ContainsFunc(m.Password, control):
			return errors.New("mail_password")
		}
	}
	if s.Ntfy != "" && !ntfyURL(s.Ntfy) {
		return errors.New("ntfy")
	}
	if q := s.Quiet; q != nil {
		if _, ok := minutes(q.From); !ok || q.From == q.To {
			return errors.New("quiet")
		}
		if _, ok := minutes(q.To); !ok {
			return errors.New("quiet")
		}
	}
	for _, t := range s.Off {
		if !slices.Contains(Topics, t) {
			return errors.New("topic")
		}
	}
	return nil
}

func control(r rune) bool { return r < ' ' || r == 0x7f }

// ntfyURL: whoever knows the address of a topic reads it, so it does not go
// through the internet in the open.
func ntfyURL(s string) bool {
	u, err := url.Parse(s)
	if err != nil || u.Hostname() == "" || u.User != nil || strings.Trim(u.Path, "/") == "" || len(s) > 500 {
		return false
	}
	if u.Scheme == "https" {
		return true
	}
	a, err := netip.ParseAddr(u.Hostname())
	home := err == nil && (a.IsPrivate() || a.IsLoopback()) || u.Hostname() == "localhost" || strings.HasSuffix(u.Hostname(), ".local")
	return u.Scheme == "http" && home
}

func minutes(s string) (int, bool) {
	t, err := time.Parse("15:04", s)
	return t.Hour()*60 + t.Minute(), err == nil && len(s) == 5
}

// At: now is a quiet hour.
func (q *Quiet) At(now time.Time) bool {
	if q == nil {
		return false
	}
	from, ok1 := minutes(q.From)
	to, ok2 := minutes(q.To)
	m := now.Hour()*60 + now.Minute()
	if !ok1 || !ok2 {
		return false
	}
	if from < to {
		return m >= from && m < to
	}
	return m >= from || m < to
}

// About is the topic of a code. What is not known here belongs to the disks,
// so that nobody misses it.
func About(code string) string {
	switch {
	case code == CodeSpaceLow || code == "space_full" || code == "pool_full_of_files" || code == "snapshots_pruned" || code == "snapshots_floor":
		return AboutSpace
	case strings.HasPrefix(code, "ups_") || code == CodeStoppedHard:
		return AboutPower
	case strings.HasPrefix(code, "backup_") || strings.HasPrefix(code, "restore_") || code == "snapshot_failed" || code == "clock_wrong":
		return AboutCopies
	}
	return AboutDisks
}

// wants: n goes out at all; now: and does not wait for the morning.
func (s Settings) wants(n Notice, at time.Time) (wants, now bool) {
	about := About(n.Code)
	grave := n.Level == Critical || about == AboutDisks && n.Level != Info
	return about == AboutDisks || !slices.Contains(s.Off, about), grave || !s.Quiet.At(at)
}

// ForApp is a notice as the media server gives it to the app at home.
type ForApp struct {
	ID    string           `json:"id"`
	Level string           `json:"level"`
	At    int64            `json:"at_ms"`
	Texts map[string]Words `json:"texts"`
}

// Words of a notice in one language.
type Words struct {
	Title string `json:"title"`
	Body  string `json:"body"`
}

// mostForApp at once: the list is not the journal.
const mostForApp = 20

// App picks from list, the newest first, what the app at home tells now: not
// read yet, of a wanted topic, and not waiting for the morning.
func (s Settings) App(list []Notice, at time.Time) []ForApp {
	out := []ForApp{}
	for _, n := range list {
		if wants, now := s.wants(n, at); n.Read || !wants || !now || len(out) == mostForApp {
			continue
		}
		alarm := n.Alarm
		if alarm.IsZero() {
			alarm = n.First
		}
		a := ForApp{ID: n.ID, Level: n.Level, At: alarm.UnixMilli(), Texts: map[string]Words{}}
		for lang := range texts {
			title, body := Text(n, lang)
			a.Texts[lang] = Words{title, body}
		}
		out = append(out, a)
	}
	return out
}

// Delivery is how one way out is doing.
type Delivery struct {
	// Sent: the alarm of a notice that has gone out, by its id.
	Sent map[string]time.Time `json:"sent,omitempty"`
	// Last one that arrived; Error since then, a code of Reason.
	Last  time.Time `json:"last,omitzero"`
	Error string    `json:"error,omitempty"`
	Fails int       `json:"fails,omitempty"`
	Next  time.Time `json:"next,omitzero"`
}

// Sender sends what has not gone out yet.
type Sender struct {
	Store          *Store
	Settings, Sent string
	Language, Host string
	Out            Out
	Now            func() time.Time
	Log            *slog.Logger
}

// oldest notice that is still told.
const oldest = 24 * time.Hour

// Deliveries so far.
func Deliveries(path string) map[string]*Delivery {
	out := map[string]*Delivery{}
	if b, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(b, &out)
	}
	for _, by := range []string{ByMail, ByNtfy} {
		if out[by] == nil {
			out[by] = &Delivery{}
		}
		if out[by].Sent == nil {
			out[by].Sent = map[string]time.Time{}
		}
	}
	return out
}

// Send everything that is due. A way that fails is tried again later and
// later: a mail service locks a box that asks with a wrong password too often.
func (s *Sender) Send(ctx context.Context) error {
	cfg, err := LoadSettings(s.Settings)
	if err != nil {
		return err
	}
	list, err := s.Store.List()
	if err != nil {
		return err
	}
	slices.Reverse(list) // the oldest first
	now, state := s.Now(), Deliveries(s.Sent)
	for by, d := range state {
		since := cfg.NtfySince
		if by == ByMail && cfg.Mail != nil {
			since = cfg.Mail.Since
		}
		if by == ByMail && cfg.Mail == nil || by == ByNtfy && cfg.Ntfy == "" {
			state[by] = &Delivery{}
			continue
		}
		var due []Notice
		there := map[string]bool{}
		for _, n := range list {
			there[n.ID] = true
			alarm := n.Alarm
			if alarm.IsZero() {
				alarm = n.First
			}
			wants, at := cfg.wants(n, now)
			if n.Read || !wants || !at || alarm.Before(since) || now.Sub(alarm) > oldest || !alarm.After(d.Sent[n.ID]) {
				continue
			}
			n.Alarm = alarm
			due = append(due, n)
		}
		for id := range d.Sent {
			if !there[id] {
				delete(d.Sent, id)
			}
		}
		if len(due) == 0 || now.Before(d.Next) {
			continue
		}
		sent, err := s.Out.send(ctx, cfg, by, due, s.Language, s.Host)
		for _, n := range due[:sent] {
			d.Sent[n.ID] = n.Alarm
		}
		if sent > 0 {
			d.Last = now
		}
		if err != nil {
			s.Log.Warn("notices", "by", by, "reason", Reason(err), "err", err)
			d.Error, d.Fails = Reason(err), d.Fails+1
			d.Next = now.Add(min(5*time.Minute<<min(d.Fails-1, 10), 6*time.Hour))
			continue
		}
		d.Error, d.Fails, d.Next = "", 0, time.Time{}
	}
	return writeState(s.Sent, state)
}

func writeState(path string, state map[string]*Delivery) error {
	b, err := json.Marshal(state)
	if err != nil {
		return err
	}
	if old, err := os.ReadFile(path); err == nil && string(old) == string(b) {
		return nil
	}
	f, err := os.CreateTemp(filepath.Dir(path), "."+filepath.Base(path)+".*") // 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(b)
	if err = errors.Join(err, f.Close()); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

// Forget the trouble of by, after its settings have changed.
func Forget(path, by string) error {
	state := Deliveries(path)
	d := state[by]
	d.Error, d.Fails, d.Next = "", 0, time.Time{}
	return writeState(path, state)
}

// send the notices, and tell how many of them went.
func (o Out) send(ctx context.Context, cfg Settings, by string, list []Notice, lang, host string) (int, error) {
	if by == ByNtfy {
		for i, n := range list {
			if err := o.Ntfy(ctx, cfg.Ntfy, n, lang); err != nil {
				return i, err
			}
		}
		return len(list), nil
	}
	// One letter for all: a night may bring many.
	subject, text := "", ""
	for i, n := range list {
		title, body := Text(n, lang)
		if i == 0 {
			subject = title
		}
		text += title + "\n" + body + "\n\n"
	}
	if len(list) > 1 {
		subject += fmt.Sprintf(" (+%d)", len(list)-1)
	}
	if err := o.Letter(ctx, *cfg.Mail, subject, text+"— Kinolune OS, "+host+"\n", host); err != nil {
		return 0, err
	}
	return len(list), nil
}

// Test sends a notice that says it is only a test.
func (o Out) Test(ctx context.Context, cfg Settings, by, lang, host string) error {
	_, err := o.send(ctx, cfg, by, []Notice{{Code: CodeTest, Level: Info, Params: map[string]string{"server": host}}}, lang, host)
	return err
}
