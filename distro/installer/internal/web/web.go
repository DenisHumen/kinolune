// SPDX-License-Identifier: MPL-2.0

// Package web is the installer of Kinolune OS in a browser (DIST-021): a phone
// or a laptop on the same network installs onto a machine that has no keyboard
// or monitor. It asks what the screens of the TUI ask and hands the same
// answers.Answers to the same installer (tui.Env); the rules, the texts and
// the list of disks are those of the TUI.
//
// Nobody gets past the PIN: it is on the screen of the machine, or the person
// put it on a USB stick (see PINFromStick). Everything travels over TLS with a
// certificate made at the start, as in the admin panel of the installed system.
package web

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math/big"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"rsc.io/qr"

	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
	"github.com/DenisHumen/kinolune/distro/installer/internal/disks"
	"github.com/DenisHumen/kinolune/distro/installer/internal/install"
	"github.com/DenisHumen/kinolune/distro/installer/internal/tui"
)

//go:embed static
var staticFiles embed.FS

const (
	cookieName = "kinolune_setup"
	// maxTries wrong PINs, then nobody may try for lockTime: a million PINs
	// take months at this pace. It counts for everybody together, because an
	// address on a home network is easily changed.
	maxTries = 5
	lockTime = time.Minute
	maxLog   = 200
)

// Phase is what the installer is doing.
type Phase string

// The phases.
const (
	PhaseReady      Phase = "ready"
	PhaseInstalling Phase = "installing"
	PhaseDone       Phase = "done"
	PhaseFailed     Phase = "failed"
)

// Options configure a Server.
type Options struct {
	Version string
	DryRun  bool
	// Edition is the one on the medium: answers.EditionServer ("" too) or
	// answers.EditionDesktop.
	Edition string
	// BIOS: started without UEFI; the page says what to turn on (BUG-426).
	BIOS bool
	// Base carries the fields nobody is asked for (image, SSH keys, kernel
	// arguments), as in the TUI.
	Base *answers.Answers
	// PIN lets people in.
	PIN string
	// StateFile tells the TUI the PIN and the phase; empty: none.
	StateFile string
	// Power reboots or powers off (tui.ActionReboot, tui.ActionPowerOff).
	Power func(action string)
	// Installed runs once when the installation has succeeded.
	Installed func()
	// Now is the clock; nil: time.Now.
	Now func() time.Time
}

// Server is the installer behind HTTP.
type Server struct {
	env tui.Env
	opt Options

	mu       sync.Mutex
	pin      string
	tries    int
	locked   time.Time
	sessions map[string]bool

	phase   Phase
	tasks   *install.Tracker
	started time.Time
	ended   time.Time
	log     []string
	err     error
	raw     *answers.Answers // as entered, for the answer file
	final   *answers.Answers // with defaults: what is installed
	hash    string
	key     string // recovery key of the encrypted disk
}

// New makes a Server and writes the state file.
func New(env tui.Env, opt Options) *Server {
	if opt.Now == nil {
		opt.Now = time.Now
	}
	s := &Server{env: env, opt: opt, pin: opt.PIN, sessions: map[string]bool{}, phase: PhaseReady}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.publish()
	return s
}

// SetPIN replaces the PIN, unless somebody is in with the old one.
func (s *Server) SetPIN(pin string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.sessions) > 0 {
		return false
	}
	s.pin = pin
	s.publish()
	return true
}

// publish tells the TUI; s.mu is held. The file is for root alone.
func (s *Server) publish() {
	if s.opt.StateFile == "" {
		return
	}
	b, _ := json.Marshal(tui.WebState{PIN: s.pin, Phase: string(s.phase)})
	if os.MkdirAll(filepath.Dir(s.opt.StateFile), 0o755) != nil {
		return
	}
	tmp := s.opt.StateFile + ".new"
	_ = os.Remove(tmp)
	if os.WriteFile(tmp, b, 0o600) == nil {
		_ = os.Rename(tmp, s.opt.StateFile)
	}
}

// NewPIN is six random digits.
func NewPIN() string {
	n, err := rand.Int(rand.Reader, big.NewInt(1_000_000))
	if err != nil {
		panic(err) // the kernel has no random numbers
	}
	d := n.String()
	return strings.Repeat("0", 6-len(d)) + d
}

// Handler serves the page and its API.
func (s *Server) Handler() http.Handler {
	static, _ := fs.Sub(staticFiles, "static")
	mux := http.NewServeMux()
	mux.Handle("GET /", http.FileServerFS(static))
	mux.HandleFunc("GET /api/hello", s.hello)
	mux.HandleFunc("POST /api/login", s.login)
	mux.HandleFunc("GET /api/machine", s.authed(s.machine))
	mux.HandleFunc("POST /api/check", s.authed(s.check))
	mux.HandleFunc("POST /api/install", s.authed(s.install))
	mux.HandleFunc("GET /api/status", s.authed(s.status))
	mux.HandleFunc("GET /api/answers", s.authed(s.answers))
	mux.HandleFunc("GET /api/key.png", s.authed(s.keyPNG))
	mux.HandleFunc("GET /api/key.txt", s.authed(s.keyText))
	mux.HandleFunc("POST /api/power", s.authed(s.power))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Cache-Control", "no-store")
		if r.Method == http.MethodPost {
			// Another site must not press the buttons.
			if o := r.Header.Get("Origin"); o != "" {
				if u, err := url.Parse(o); err != nil || u.Host != r.Host {
					fail(w, http.StatusForbidden, "origin")
					return
				}
			}
			if t, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type")); t != "application/json" {
				fail(w, http.StatusUnsupportedMediaType, "json")
				return
			}
			r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
		}
		mux.ServeHTTP(w, r)
	})
}

// Redirect sends plain HTTP to HTTPS: people type the bare address.
func Redirect(w http.ResponseWriter, r *http.Request) {
	host := r.Host
	if u, err := url.Parse("//" + r.Host); err == nil && u.Hostname() != "" {
		host = u.Hostname()
		if strings.Contains(host, ":") {
			host = "[" + host + "]"
		}
	}
	w.Header().Set("Cache-Control", "no-store")
	http.Redirect(w, r, "https://"+host+"/", http.StatusTemporaryRedirect)
}

func reply(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, what string) {
	reply(w, code, map[string]string{"error": what})
}

func read(w http.ResponseWriter, r *http.Request, v any) bool {
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		fail(w, http.StatusBadRequest, "json")
		return false
	}
	return true
}

// --- who is there ----------------------------------------------------------

func (s *Server) signedIn(r *http.Request) bool {
	c, err := r.Cookie(cookieName)
	if err != nil {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.sessions[c.Value]
}

func (s *Server) authed(h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !s.signedIn(r) {
			fail(w, http.StatusUnauthorized, "pin")
			return
		}
		h(w, r)
	}
}

// hello is all that a stranger learns: the version, the texts, and that this
// computer cannot be installed to without UEFI.
func (s *Server) hello(w http.ResponseWriter, r *http.Request) {
	lang := r.URL.Query().Get("lang")
	texts := tui.Texts(lang, s.opt.Edition)
	i := 0
	for n, l := range tui.Languages {
		if l.Code == lang {
			i = n
		}
	}
	for k, v := range pageTexts {
		texts[k] = v[i]
	}
	type language struct {
		Code string `json:"code"`
		Name string `json:"name"`
	}
	var langs []language
	for _, l := range tui.Languages {
		langs = append(langs, language{l.Code, l.Name})
	}
	reply(w, http.StatusOK, map[string]any{
		"version": s.opt.Version, "dry_run": s.opt.DryRun, "bios": s.opt.BIOS, "desktop": s.desktop(),
		"languages": langs, "lang": tui.Languages[i].Code, "texts": texts, "signed_in": s.signedIn(r),
	})
}

func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	var in struct {
		PIN string `json:"pin"`
	}
	if !read(w, r, &in) {
		return
	}
	pin := digits(in.PIN)
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.opt.Now()
	if wait := s.locked.Sub(now); wait > 0 {
		reply(w, http.StatusTooManyRequests, map[string]any{"error": "wait", "seconds": int(wait/time.Second) + 1})
		return
	}
	if s.pin == "" || subtle.ConstantTimeCompare([]byte(pin), []byte(s.pin)) != 1 {
		if s.tries++; s.tries >= maxTries {
			s.tries, s.locked = 0, now.Add(lockTime)
		}
		fail(w, http.StatusUnauthorized, "pin")
		return
	}
	s.tries = 0
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		fail(w, http.StatusInternalServerError, "random")
		return
	}
	token := hex.EncodeToString(b)
	s.sessions[token] = true
	http.SetCookie(w, &http.Cookie{Name: cookieName, Value: token, Path: "/", HttpOnly: true, Secure: true, SameSite: http.SameSiteStrictMode})
	reply(w, http.StatusOK, map[string]any{})
}

// digits drops the space the screen shows in the middle of the PIN.
func digits(s string) string {
	return strings.Map(func(r rune) rune {
		if r >= '0' && r <= '9' {
			return r
		}
		return -1
	}, s)
}

// --- the machine and the answers ---------------------------------------------

type disk struct {
	ID       string   `json:"id"`
	Path     string   `json:"path"`
	Name     string   `json:"name"`
	Model    string   `json:"model"`
	Size     string   `json:"size"`
	Bytes    uint64   `json:"bytes"`
	Kind     string   `json:"kind"`
	Serial   string   `json:"serial,omitempty"`
	HasData  bool     `json:"has_data"`
	Findings []string `json:"findings"`
	// What is suggested for this disk: files on it too, and the size of the system.
	Data    bool `json:"data"`
	RootGiB int  `json:"root_gib"`
}

// diskID names the disk itself, not its place: /dev/sda may be another disk
// after somebody pulled a cable between the choice and the installation.
func diskID(d disks.Disk) string {
	b, _ := json.Marshal([]any{d.Path, d.RawModel, d.Serial, d.WWN, d.Size})
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

func (s *Server) machine(w http.ResponseWriter, r *http.Request) {
	lang := r.URL.Query().Get("lang")
	all, err := s.env.Disks()
	if err != nil {
		reply(w, http.StatusInternalServerError, map[string]string{"error": "disks", "text": err.Error()})
		return
	}
	cands, blocked := tui.SplitDisks(lang, all)
	list := []disk{}
	for _, d := range cands {
		x := disk{ID: diskID(d), Path: d.Path, Name: d.Name, Model: d.Model, Size: tui.Units(lang, d.SizeString()), Bytes: d.Size,
			Kind: d.KindLabel(), Serial: d.MaskedSerial(), HasData: d.HasData(), Findings: []string{}}
		if x.RootGiB = answers.DefaultRootSizeGiB; !s.desktop() {
			x.Data, x.RootGiB = install.Suggest(d.Size)
		}
		for _, f := range d.Findings {
			x.Findings = append(x.Findings, tui.FindingText(lang, f))
		}
		list = append(list, x)
	}
	type no struct {
		Title  string `json:"title"`
		Reason string `json:"reason"`
	}
	others := []no{}
	for _, b := range blocked {
		if b.Disk.ExcludeReason != disks.ExcludeVirtual {
			others = append(others, no{strings.TrimSpace(b.Disk.Model + ", " + tui.Units(lang, b.Disk.SizeString())), b.Reason})
		}
	}
	type port struct {
		Name    string `json:"name"`
		MAC     string `json:"mac"`
		Carrier bool   `json:"carrier"`
	}
	ports := []port{}
	for _, i := range s.env.Interfaces() {
		ports = append(ports, port{i.Name, i.MAC, i.Carrier})
	}
	def := s.defaults(lang)
	keyboards := []choice{}
	for _, k := range answers.Keyboards {
		keyboards = append(keyboards, choice{k, tui.KeyboardText(k)})
	}
	if !slices.Contains(answers.Keyboards, def.Keyboard) && def.Keyboard != "" {
		keyboards = append(keyboards, choice{def.Keyboard, tui.KeyboardText(def.Keyboard)})
	}
	reply(w, http.StatusOK, map[string]any{
		"keyboards": keyboards, "zones": answers.Timezones, "old_zones": answers.OldTimezones,
		"disks": list, "blocked": others, "ports": ports, "tpm": s.env.TPM(),
		"system_bytes": install.ESPSize + install.BootSize,
		"min_size":     tui.Units(lang, disks.FormatDecimal(disks.DefaultMinSize)),
		"defaults":     def,
		"suggest":      s.opt.Base == nil, // an answer file has its own layout
	})
}

type choice struct {
	Value string `json:"value"`
	Name  string `json:"name"`
}

func (s *Server) desktop() bool { return s.opt.Edition == answers.EditionDesktop }

// Form is what the page sends.
type Form struct {
	Lang     string `json:"lang"`
	Disk     string `json:"disk"` // disk.ID
	Data     bool   `json:"data"`
	RootGiB  int    `json:"root_gib"`
	Pool     string `json:"pool"`
	Encrypt  bool   `json:"encrypt"`
	Hostname string `json:"hostname"`
	User     string `json:"user"`
	FullName string `json:"full_name"`
	Password string `json:"password"`
	Again    string `json:"again"`
	Port     string `json:"port"`
	Static   bool   `json:"static"`
	Address  string `json:"address"`
	Gateway  string `json:"gateway"`
	DNS      string `json:"dns"`
	// Desktop only.
	Start    string `json:"start"`
	Keyboard string `json:"keyboard"`
	Timezone string `json:"timezone"`
	// Confirm is the name of the disk, typed by the person (install only).
	Confirm string `json:"confirm"`
}

func (s *Server) defaults(lang string) Form {
	b := answers.Answers{}
	if s.opt.Base != nil {
		b = *s.opt.Base
	}
	f := Form{Data: b.Disk.DataPartition, RootGiB: b.Disk.RootSizeGiB, Pool: b.Disk.DataPool, Encrypt: b.Disk.Encrypt, Hostname: b.Hostname,
		User: b.User.Name, FullName: b.User.FullName, Port: b.Network.Interface, Static: b.Network.Mode == answers.NetworkStatic,
		Address: b.Network.Address, Gateway: b.Network.Gateway, DNS: strings.Join(b.Network.DNS, ", ")}
	if f.RootGiB == 0 {
		f.RootGiB = answers.DefaultRootSizeGiB
	}
	if f.Pool == "" {
		f.Pool = answers.DefaultDataPool
	}
	if f.Hostname == "" {
		f.Hostname = answers.HostnameOf(s.opt.Edition)
	}
	if f.User == "" && !s.desktop() {
		f.User = "admin"
	}
	if s.desktop() {
		f.Data = false
		f.Start, f.Keyboard, f.Timezone = b.Start, b.Keyboard, b.Timezone
		if f.Start == "" {
			f.Start = answers.StartTV
		}
		if f.Keyboard == "" {
			f.Keyboard = answers.KeyboardOf(lang)
		}
		// An empty zone: the page takes that of the phone.
	}
	return f
}

// answersOf turns the form into an answer file on top of Options.Base; the
// disk is looked up among those that are there now.
func (s *Server) answersOf(f Form) (*answers.Answers, *disks.Disk, error) {
	all, err := s.env.Disks()
	if err != nil {
		return nil, nil, err
	}
	var target *disks.Disk
	cands, _ := tui.SplitDisks(f.Lang, all)
	for i := range cands {
		if diskID(cands[i]) == f.Disk {
			target = &cands[i]
		}
	}
	a := answers.Answers{}
	if s.opt.Base != nil {
		b, _ := json.Marshal(s.opt.Base)
		_ = json.Unmarshal(b, &a)
	}
	a.Version = answers.SchemaVersion
	if target != nil {
		a.Disk.Path = target.Path
	}
	a.Disk.DataPartition, a.Disk.RootSizeGiB, a.Disk.DataPool = f.Data, 0, ""
	if f.Data {
		a.Disk.RootSizeGiB, a.Disk.DataPool = f.RootGiB, strings.TrimSpace(f.Pool)
		if f.RootGiB <= 0 {
			a.Disk.RootSizeGiB = -1 // 0 would mean "the default"
		}
	}
	a.Disk.Encrypt = f.Encrypt
	a.Hostname = strings.TrimSpace(f.Hostname)
	a.User.Name, a.User.FullName = strings.TrimSpace(f.User), strings.TrimSpace(f.FullName)
	if f.Password != "" || a.User.PasswordHash == "" {
		a.User.Password, a.User.PasswordHash = f.Password, ""
	}
	a.Network = answers.Network{Mode: answers.NetworkDHCP, Interface: f.Port}
	if f.Static {
		a.Network.Mode = answers.NetworkStatic
		a.Network.Address, a.Network.Gateway = strings.TrimSpace(f.Address), strings.TrimSpace(f.Gateway)
		a.Network.DNS = strings.FieldsFunc(f.DNS, func(r rune) bool { return r == ',' || r == ' ' || r == ';' })
	}
	a.Language = f.Lang
	if s.desktop() {
		a.Edition = s.opt.Edition
		a.Start, a.Keyboard, a.Timezone = f.Start, f.Keyboard, f.Timezone
	}
	return &a, target, nil
}

// checked are the answers and what is wrong with them.
func (s *Server) checked(f Form) (*answers.Answers, *disks.Disk, map[string]string, error) {
	a, target, err := s.answersOf(f)
	if err != nil {
		return nil, nil, nil, err
	}
	errs := tui.Check(f.Lang, a, target, f.Password, f.Again)
	if f.Encrypt && !s.env.TPM() {
		errs["layout"] = tui.Texts(f.Lang, s.opt.Edition)["layout.notpm"]
	}
	if target == nil {
		errs["disk"] = pageText(f.Lang, "web.disk_gone")
		if f.Disk == "" {
			errs["disk"] = pageText(f.Lang, "web.choose_disk")
		}
		delete(errs, "other")
	}
	return a, target, errs, nil
}

func (s *Server) check(w http.ResponseWriter, r *http.Request) {
	var f Form
	if !read(w, r, &f) {
		return
	}
	_, _, errs, err := s.checked(f)
	if err != nil {
		reply(w, http.StatusInternalServerError, map[string]string{"error": "disks", "text": err.Error()})
		return
	}
	reply(w, http.StatusOK, map[string]any{"errors": errs})
}

// --- installing --------------------------------------------------------------

func (s *Server) install(w http.ResponseWriter, r *http.Request) {
	var f Form
	if !read(w, r, &f) {
		return
	}
	if s.opt.BIOS {
		fail(w, http.StatusConflict, "bios")
		return
	}
	a, target, errs, err := s.checked(f)
	if err != nil {
		reply(w, http.StatusInternalServerError, map[string]string{"error": "disks", "text": err.Error()})
		return
	}
	if target != nil && f.Confirm != target.Name && f.Confirm != target.Path {
		errs["confirm"] = pageText(f.Lang, "web.confirm_wrong", target.Name)
	}
	if len(errs) > 0 {
		reply(w, http.StatusUnprocessableEntity, map[string]any{"error": "answers", "errors": errs})
		return
	}
	raw, _ := json.Marshal(a)
	final := &answers.Answers{}
	_ = json.Unmarshal(raw, final)
	final.ApplyDefaults()

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.phase == PhaseInstalling || s.phase == PhaseDone {
		fail(w, http.StatusConflict, string(s.phase))
		return
	}
	s.phase, s.tasks, s.started, s.log, s.err = PhaseInstalling, install.NewTracker(), s.opt.Now(), nil, nil
	s.raw, s.final, s.hash, s.key = a, final, "", ""
	s.publish()
	go s.run(final)
	reply(w, http.StatusAccepted, map[string]any{})
}

// run installs. It does not end with the page: a phone goes to sleep.
func (s *Server) run(a *answers.Answers) {
	out := &sink{s: s}
	out.LineWriter = kit.LineWriter{Line: out.line}
	hash, err := s.env.Install(context.Background(), a, out)
	out.Flush()
	if err == nil && s.opt.Installed != nil {
		s.opt.Installed() // before "done": then the stick may be pulled out
	}
	s.mu.Lock()
	s.hash, s.err, s.ended = hash, err, s.opt.Now()
	s.phase = PhaseDone
	if err != nil {
		s.phase = PhaseFailed
	}
	s.publish()
	s.mu.Unlock()
}

// sink takes the log and the progress of the installer.
type sink struct {
	kit.LineWriter
	s *Server
}

var (
	_ io.Writer        = (*sink)(nil)
	_ tui.ProgressSink = (*sink)(nil)
	_ tui.KeySink      = (*sink)(nil)
)

func (k *sink) line(l string) {
	k.s.mu.Lock()
	defer k.s.mu.Unlock()
	k.s.log = append(k.s.log, l)
	if len(k.s.log) > maxLog {
		k.s.log = k.s.log[len(k.s.log)-maxLog:]
	}
}

// Progress implements tui.ProgressSink.
func (k *sink) Progress(e install.Event) {
	k.s.mu.Lock()
	defer k.s.mu.Unlock()
	k.s.tasks.Apply(e)
}

// RecoveryKey implements tui.KeySink.
func (k *sink) RecoveryKey(key string) {
	k.s.mu.Lock()
	defer k.s.mu.Unlock()
	k.s.key = key
}

type task struct {
	ID       string  `json:"id"`
	State    string  `json:"state"`
	Fraction float64 `json:"fraction"` // -1: not known
	Done     int64   `json:"done,omitempty"`
	Total    int64   `json:"total,omitempty"`
	Speed    float64 `json:"speed,omitempty"`
	Bytes    bool    `json:"bytes,omitempty"`
}

var stateNames = map[install.State]string{install.Pending: "pending", install.Running: "running", install.Finished: "done", install.Failed: "failed"}

func (s *Server) status(w http.ResponseWriter, _ *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := map[string]any{"phase": s.phase}
	if s.phase != PhaseReady {
		now := s.opt.Now()
		if s.phase != PhaseInstalling {
			now = s.ended
		}
		ms := now.Sub(s.started).Milliseconds()
		tasks := []task{}
		for _, k := range s.tasks.Tasks {
			t := task{ID: string(k.ID), State: stateNames[k.State], Fraction: k.Fraction(), Done: k.Done, Total: k.Total, Speed: k.Speed, Bytes: k.Bytes}
			tasks = append(tasks, t)
		}
		out["tasks"], out["overall"] = tasks, s.tasks.Overall(ms)
		out["elapsed"], out["left"] = ms/1000, int64(s.tasks.Remaining(ms).Seconds())
		out["log"] = s.log
		if s.err != nil {
			out["text"] = s.err.Error()
			out["busy"] = errors.Is(s.err, tui.ErrBusy)
		}
		if s.phase == PhaseDone {
			out["recovery_key"] = s.key
			out["url"], out["user"] = tui.AdminURL(s.final), s.final.User.Name
			out["start"] = s.final.Start
			if s.final.Network.Mode == answers.NetworkStatic {
				ip, _, _ := strings.Cut(s.final.Network.Address, "/")
				out["address"] = ip
			}
		}
	}
	reply(w, http.StatusOK, out)
}

// answers is the file for a repeat installation, with the hash of the
// password; without a hash (a dry run) it is not given out.
func (s *Server) answers(w http.ResponseWriter, _ *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.phase != PhaseDone {
		fail(w, http.StatusConflict, string(s.phase))
		return
	}
	data, hashed := tui.AnswerFile(s.raw, s.hash)
	if !hashed {
		fail(w, http.StatusConflict, "no_hash")
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Disposition", `attachment; filename="`+tui.AnswerFileName+`"`)
	_, _ = w.Write(data)
}

// recovery is the key to write down, or "" with the answer sent.
func (s *Server) recovery(w http.ResponseWriter) string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.phase != PhaseDone || s.key == "" {
		fail(w, http.StatusConflict, "no_key")
		return ""
	}
	return s.key
}

func (s *Server) keyPNG(w http.ResponseWriter, _ *http.Request) {
	key := s.recovery(w)
	if key == "" {
		return
	}
	c, err := qr.Encode(key, qr.M)
	if err != nil {
		fail(w, http.StatusInternalServerError, "qr")
		return
	}
	w.Header().Set("Content-Type", "image/png")
	_, _ = w.Write(c.PNG())
}

func (s *Server) keyText(w http.ResponseWriter, _ *http.Request) {
	key := s.recovery(w)
	if key == "" {
		return
	}
	s.mu.Lock()
	host := s.final.Hostname
	s.mu.Unlock()
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Content-Disposition", `attachment; filename="`+host+`-recovery-key.txt"`)
	fmt.Fprintf(w, "Kinolune OS, %s\n%s\n", host, key)
}

func (s *Server) power(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Action string `json:"action"`
	}
	if !read(w, r, &in) {
		return
	}
	if in.Action != tui.ActionReboot && in.Action != tui.ActionPowerOff {
		fail(w, http.StatusBadRequest, "action")
		return
	}
	s.mu.Lock()
	busy := s.phase == PhaseInstalling
	s.mu.Unlock()
	if busy {
		fail(w, http.StatusConflict, "installing")
		return
	}
	reply(w, http.StatusAccepted, map[string]any{})
	if s.opt.Power != nil {
		s.opt.Power(in.Action)
	}
}
