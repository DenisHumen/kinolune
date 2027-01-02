// SPDX-License-Identifier: MPL-2.0

// Package tui is the full-screen installer of Kinolune OS (DIST-006): a
// Bubble Tea front end that asks the questions of the answer file one screen
// at a time, then hands the very same answers.Answers to the installer of
// DIST-005 (through Env). It looks like the management in the terminal
// (distro/console) and works on the Linux console (tty1), a serial console and
// 80x24.
package tui

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
	"github.com/DenisHumen/kinolune/distro/installer/internal/disks"
	"github.com/DenisHumen/kinolune/distro/installer/internal/install"
)

type screen int

const (
	scrLang screen = iota
	scrDisk
	scrLayout
	scrHost
	scrUser
	scrNet
	scrSummary
	scrProgress
	scrDone
	scrSave
	scrKey
	scrDesk // Desktop only: between the user and the network
)

// MinPasswordLen is the shortest admin password the TUI accepts.
const MinPasswordLen = 8

// Actions the TUI hands back to the live system when it exits.
const (
	ActionReboot   = "reboot"
	ActionPowerOff = "poweroff"
	ActionMenu     = "menu"
)

// Options configure a Model.
type Options struct {
	Version string
	DryRun  bool
	// BIOS: the computer was started without UEFI. The first screen says what
	// to turn on, and no other screen can be reached (BUG-426).
	BIOS bool
	// Lang preselects the language ("uk", "en", "ru"); default uk.
	Lang string
	// Edition is the one on the medium: answers.EditionServer ("" too) or
	// answers.EditionDesktop.
	Edition string
	// Base pre-fills the answers (a saved answer file for a repeat install)
	// and carries the fields the TUI does not ask (image, SSH keys, kernel args).
	Base *answers.Answers
	// LogPath is where the full installation log is kept (shown to the user).
	LogPath string
	// Tick refreshes the clock on the progress screen; 0 disables it (tests).
	Tick time.Duration
	// Now is the clock; nil: time.Now.
	Now func() time.Time
	// Console: a Linux console, whose font lacks some signs.
	Console bool
	// Repaint lists full repaints after the start (BUG-033). The Linux
	// console of the live ISO may get its Cyrillic font only after the first
	// screen is drawn (systemd-vconsole-setup runs again when the graphics
	// driver takes over the console), and the cells already drawn keep the
	// glyphs of the old font: the first screen came out in Latin letters.
	// Empty: no repaints (tests).
	Repaint []time.Duration
	// Web reads what the web page of the installer says (DIST-021); nil: there
	// is none. It is asked again every WebPoll: the network comes up later.
	Web     func() *WebState
	WebPoll time.Duration
}

// Model is the Bubble Tea model of the installer.
type Model struct {
	env  Env
	opt  Options
	w, h int
	lang int
	scr  screen
	msg  string // error or status line above the footer

	langIdx int

	all     []disks.Disk
	cands   []disks.Disk
	blocked []blockedDisk
	diskErr error
	diskIdx int
	target  *disks.Disk

	forms   map[screen]*kit.Form
	ifaces  []Iface
	confirm textinput.Model

	// The choices of scrDesk, and what was suggested there.
	keyboards, zones []string
	suggested        [2]string

	raw   *answers.Answers // as the user gave them (saved for repeat installs)
	final *answers.Answers // with defaults, validated: what is installed

	logCh    chan tea.Msg
	logLines []string
	tasks    *install.Tracker // progress of every task (DIST-034)
	showLog  bool             // L: the command log instead of the tasks
	stepLine string
	started  time.Time
	now      time.Time
	err      error
	hash     string
	recovery string // key of the encrypted disk, until it is written down
	tpm      bool

	web *WebState

	menu    []string
	menuIdx int

	quitOpen bool
	quitIdx  int

	saves   []SaveTarget
	saveIdx int

	action string
}

type blockedDisk struct {
	disk   disks.Disk
	reason string
}

type (
	logMsg  string
	progMsg install.Event
	doneMsg struct {
		hash string
		err  error
	}
	tickMsg time.Time
	webMsg  struct{}
)

// New builds the model.
func New(env Env, opt Options) *Model {
	if opt.Now == nil {
		opt.Now = time.Now
	}
	if opt.Version == "" {
		opt.Version = "dev"
	}
	m := &Model{env: env, opt: opt, w: 80, h: 24}
	if opt.Lang != "" {
		m.lang = langIndex(opt.Lang)
	} else if opt.Base != nil && opt.Base.Language != "" {
		m.lang = langIndex(opt.Base.Language)
	}
	m.langIdx = m.lang
	m.ifaces, m.tpm = env.Interfaces(), env.TPM()
	m.buildForms()
	m.confirm = kit.NewInput("", false)
	if opt.Web != nil {
		m.web = opt.Web()
	}
	return m
}

// Action is what the user chose on the last screen: ActionReboot,
// ActionPowerOff, ActionMenu or "" (left without a choice).
func (m *Model) Action() string { return m.action }

// Lang is the chosen language code.
func (m *Model) Lang() string { return Languages[m.lang].Code }

// Init implements tea.Model.
func (m *Model) Init() tea.Cmd {
	return tea.Batch(kit.Repaints(m.opt.Repaint), m.pollWeb())
}

func (m *Model) pollWeb() tea.Cmd {
	if m.opt.Web == nil || m.opt.WebPoll <= 0 {
		return nil
	}
	return tea.Tick(m.opt.WebPoll, func(time.Time) tea.Msg { return webMsg{} })
}

func (m *Model) base() answers.Answers {
	if m.opt.Base != nil {
		return cloneAnswers(m.opt.Base)
	}
	return answers.Answers{}
}

func cloneAnswers(a *answers.Answers) answers.Answers {
	var out answers.Answers
	b, _ := json.Marshal(a)
	_ = json.Unmarshal(b, &out)
	return out
}

// Update implements tea.Model.
func (m *Model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		// A serial console reports 0x0: assume the classic 80x24.
		m.w, m.h = msg.Width, msg.Height
		if m.w < 40 {
			m.w = 80
		}
		if m.h < 12 {
			m.h = 24
		}
		return m, nil
	case logMsg:
		m.addLog(string(msg))
		m.now = m.opt.Now()
		return m, m.waitLog()
	case progMsg:
		m.tasks.Apply(install.Event(msg))
		m.now = m.opt.Now()
		return m, m.waitLog()
	case keyMsg:
		m.recovery = string(msg)
		return m, m.waitLog()
	case doneMsg:
		m.finish(msg)
		return m, nil
	case kit.RepaintMsg:
		// Clear the screen: the next frame is drawn whole, with the font
		// the console has now.
		return m, tea.ClearScreen
	case webMsg:
		m.web = m.opt.Web()
		return m, m.pollWeb()
	case tickMsg:
		if m.scr != scrProgress {
			return m, nil
		}
		m.now = m.opt.Now()
		return m, m.tick()
	case tea.KeyMsg:
		return m.key(msg)
	}
	return m, nil
}

func (m *Model) key(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	if k.String() == "ctrl+c" {
		if m.scr == scrProgress {
			m.msg = tr(m.lang, "prog.busy")
			return m, nil
		}
		if m.opt.BIOS {
			m.lang = m.langIdx
		}
		m.quitOpen, m.quitIdx = true, 0
		return m, nil
	}
	if m.scr == scrProgress {
		// L (Д on a Cyrillic layout) switches between the tasks and the log.
		switch k.String() {
		case "l", "L", "д", "Д":
			m.showLog, m.msg = !m.showLog, ""
		}
		return m, nil
	}
	if m.quitOpen {
		return m.quitKey(k)
	}
	m.msg = ""
	switch m.scr {
	case scrLang:
		return m.langKey(k)
	case scrDisk:
		return m.diskKey(k)
	case scrLayout, scrHost, scrUser, scrNet, scrDesk:
		return m.formKey(k)
	case scrSummary:
		return m.summaryKey(k)
	case scrDone:
		return m.doneKey(k)
	case scrSave:
		return m.saveKey(k)
	case scrKey:
		return m.keyKey(k)
	}
	return m, nil
}

// --- language ------------------------------------------------------------

func (m *Model) langKey(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch k.String() {
	case "enter":
		m.lang = m.langIdx
		if m.opt.BIOS {
			m.quitOpen, m.quitIdx = true, 0
			return m, nil
		}
		m.buildForms() // labels of choices follow the language
		m.loadDisks()
		m.scr = scrDisk
	default:
		m.langIdx = kit.Move(m.langIdx, len(Languages), k.String())
		m.lang = m.langIdx // the header and the keys speak it at once
	}
	return m, nil
}

// --- disk ----------------------------------------------------------------

func (m *Model) loadDisks() {
	m.all, m.diskErr = m.env.Disks()
	m.cands, m.blocked = splitDisks(m.lang, m.all)
	if m.diskIdx >= len(m.cands) {
		m.diskIdx = 0
	}
	if m.target != nil {
		for i, d := range m.cands {
			if d.Path == m.target.Path {
				m.diskIdx = i
			}
		}
	}
}

// chooseDisk makes path the install target. The safety rules are those of
// the non-interactive installer (install.ResolveTarget): the boot media, a
// mounted or too small disk and partitions are refused.
func (m *Model) chooseDisk(path string) error {
	d, err := install.ResolveTarget(path, m.all, nil)
	if err != nil {
		return err
	}
	// Another disk: what fits it. Not over an answer file, and not over what
	// was typed for this disk.
	if m.opt.Base == nil && !m.desktop() && (m.target == nil || m.target.Path != d.Path || m.target.Size != d.Size) {
		data, root := install.Suggest(d.Size)
		m.forms[scrLayout].Get("data").On = data
		m.forms[scrLayout].Get("root").In.SetValue(strconv.Itoa(root))
	}
	m.target = &d
	return nil
}

func (m *Model) diskKey(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch k.String() {
	case "esc":
		m.scr = scrLang
	case "r", "R", "к", "К":
		m.loadDisks()
	case "enter":
		if len(m.cands) == 0 {
			return m, nil
		}
		if err := m.chooseDisk(m.cands[m.diskIdx].Path); err != nil {
			m.msg = err.Error()
			return m, nil
		}
		m.scr = m.beside(1)
		m.focusForm()
	default:
		m.diskIdx = kit.Move(m.diskIdx, len(m.cands), k.String())
	}
	return m, nil
}

// --- forms ---------------------------------------------------------------

func (m *Model) val(s screen, id string) string {
	return strings.TrimSpace(m.forms[s].Get(id).In.Value())
}

func (m *Model) buildForms() {
	b := m.base()
	old := m.forms
	text := func(s screen, id, label, value string, secret bool, show func() bool) *kit.Field {
		f := &kit.Field{ID: id, Label: label, Kind: kit.Text, In: kit.NewInput(value, secret), Show: show}
		if old != nil {
			f.In.SetValue(old[s].Get(id).In.Value())
		}
		return f
	}
	dataOn := func() bool { return m.forms[scrLayout].Get("data").On }
	static := func() bool { return m.forms[scrNet].Get("mode").Sel == 1 }

	root, pool := strconv.Itoa(answers.DefaultRootSizeGiB), answers.DefaultDataPool
	if b.Disk.RootSizeGiB > 0 {
		root = strconv.Itoa(b.Disk.RootSizeGiB)
	}
	if b.Disk.DataPool != "" {
		pool = b.Disk.DataPool
	}
	server := func() bool { return !m.desktop() }
	layout := &kit.Form{Fields: []*kit.Field{
		{ID: "data", Label: "layout.data", Kind: kit.Toggle, On: b.Disk.DataPartition && server(), Show: server},
		text(scrLayout, "root", "layout.root", root, false, dataOn),
		text(scrLayout, "pool", "layout.pool", pool, false, dataOn),
		{ID: "crypt", Label: "layout.crypt", Kind: kit.Toggle, On: b.Disk.Encrypt, Show: func() bool { return m.tpm || b.Disk.Encrypt }},
	}}
	host := b.Hostname
	if host == "" {
		host = answers.HostnameOf(m.opt.Edition)
	}
	hostF := &kit.Form{Fields: []*kit.Field{text(scrHost, "hostname", "host.name", host, false, nil)}}
	user := b.User.Name
	if user == "" && !m.desktop() { // there it is a person, not a role
		user = "admin"
	}
	userF := &kit.Form{Fields: []*kit.Field{
		text(scrUser, "name", "user.name", user, false, nil),
		text(scrUser, "full", "user.full", b.User.FullName, false, nil),
		text(scrUser, "pw", "user.pw", "", true, nil),
		text(scrUser, "pw2", "user.pw2", "", true, nil),
	}}

	ifaceOpts := []string{tr(m.lang, "net.any")}
	ifaceSel := 0
	for i, x := range m.ifaces {
		state := tr(m.lang, "net.nocable")
		if x.Carrier {
			state = tr(m.lang, "net.cable")
		}
		ifaceOpts = append(ifaceOpts, fmt.Sprintf("%s, %s, %s", x.Name, x.MAC, state))
		if x.Name == b.Network.Interface {
			ifaceSel = i + 1
		}
	}
	mode := 0
	if b.Network.Mode == answers.NetworkStatic {
		mode = 1
	}
	netF := &kit.Form{Fields: []*kit.Field{
		{ID: "mode", Label: "net.mode", Kind: kit.Choice, Opts: []string{tr(m.lang, "net.dhcp"), tr(m.lang, "net.static")}, Sel: mode},
		{ID: "iface", Label: "net.iface", Kind: kit.Choice, Opts: ifaceOpts, Sel: ifaceSel},
		text(scrNet, "address", "net.address", b.Network.Address, false, static),
		text(scrNet, "gateway", "net.gateway", b.Network.Gateway, false, static),
		text(scrNet, "dns", "net.dns", strings.Join(b.Network.DNS, ", "), false, static),
	}}
	if old != nil {
		layout.Get("data").On = old[scrLayout].Get("data").On
		layout.Get("crypt").On = old[scrLayout].Get("crypt").On
		netF.Get("mode").Sel = old[scrNet].Get("mode").Sel
		netF.Get("iface").Sel = old[scrNet].Get("iface").Sel
	}
	m.forms = map[screen]*kit.Form{scrLayout: layout, scrHost: hostF, scrUser: userF, scrNet: netF}
	if m.desktop() {
		m.forms[scrDesk] = m.deskForm(b, old[scrDesk])
	}
}

func (m *Model) focusForm() {
	if f := m.forms[m.scr]; f != nil {
		f.FocusInput()
	}
}

func (m *Model) formKey(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	f := m.forms[m.scr]
	vis := f.Visible()
	cur := vis[f.Focus]
	switch k.String() {
	case "esc":
		m.scr = m.beside(-1)
		m.focusForm()
		return m, nil
	case "up", "shift+tab", "down", "tab":
		f.Focus = kit.Move(f.Focus, len(vis), k.String())
		m.focusForm()
		return m, nil
	case "enter":
		if f.Focus < len(vis)-1 {
			f.Focus++
			m.focusForm()
			return m, nil
		}
		if field, msg := m.checkScreen(m.scr); msg != "" {
			m.msg = msg
			if i := slices.IndexFunc(f.Visible(), func(x *kit.Field) bool { return x.ID == field }); i >= 0 {
				f.Focus = i
				m.focusForm()
			}
			return m, nil
		}
		m.scr = m.beside(1)
		if m.scr == scrSummary {
			m.enterSummary()
		} else {
			m.focusForm()
		}
		return m, nil
	}
	return m, cur.Update(k)
}

// buildAnswers turns the screens into an answer file, on top of Options.Base.
func (m *Model) buildAnswers() *answers.Answers {
	a := m.base()
	a.Version = answers.SchemaVersion
	if m.target != nil {
		a.Disk.Path = m.target.Path
	}
	l := m.forms[scrLayout]
	a.Disk.DataPartition = l.Get("data").On
	a.Disk.RootSizeGiB, a.Disk.DataPool = 0, ""
	if a.Disk.DataPartition {
		n, err := strconv.Atoi(m.val(scrLayout, "root"))
		if err != nil {
			n = -1
		}
		a.Disk.RootSizeGiB = n
		a.Disk.DataPool = m.val(scrLayout, "pool")
	}
	a.Disk.Encrypt = l.Get("crypt").On
	a.Hostname = m.val(scrHost, "hostname")
	a.User.Name = m.val(scrUser, "name")
	a.User.FullName = m.val(scrUser, "full")
	if pw := m.forms[scrUser].Get("pw").In.Value(); pw != "" || a.User.PasswordHash == "" {
		a.User.Password, a.User.PasswordHash = pw, ""
	}
	n := m.forms[scrNet]
	a.Network = answers.Network{Mode: answers.NetworkDHCP}
	if i := n.Get("iface").Sel; i > 0 && i <= len(m.ifaces) {
		a.Network.Interface = m.ifaces[i-1].Name
	}
	if n.Get("mode").Sel == 1 {
		a.Network.Mode = answers.NetworkStatic
		a.Network.Address = m.val(scrNet, "address")
		a.Network.Gateway = m.val(scrNet, "gateway")
		for _, d := range strings.FieldsFunc(m.val(scrNet, "dns"), func(r rune) bool { return r == ',' || r == ' ' || r == ';' }) {
			a.Network.DNS = append(a.Network.DNS, d)
		}
	}
	a.Language = Languages[m.lang].Code
	if m.desktop() {
		a.Edition = m.opt.Edition
		m.deskAnswers(&a)
	}
	return &a
}

// fieldRules map a prefix of answers.Validate errors to a localised message
// and to the field it is about.
var fieldRules = map[screen][]struct{ prefix, key, field string }{
	scrLayout: {{"disk.root_size_gib", "err.root_size", "root"}, {"disk.data_pool", "err.data_pool", "pool"}},
	scrHost:   {{"hostname", "err.hostname", "hostname"}},
	scrUser:   {{"user.name", "err.user", "name"}, {"user.full_name", "err.full", "full"}},
	scrDesk:   {{"keyboard", "err.keyboard", "keyboard"}, {"timezone", "err.timezone", "zone"}},
	scrNet: {{"network.address", "err.address", "address"}, {"network.gateway", "err.gateway", "gateway"},
		{"network.dns", "err.dns", "dns"}, {"network", "err.network", "mode"}},
}

// checkScreen validates what screen s asks, with the rules of the answer
// file (answers.Validate) plus the TUI's own (password twice). It names the
// field that is wrong too: the cursor goes there.
func (m *Model) checkScreen(s screen) (field, msg string) {
	a := m.buildAnswers()
	if field, msg := checkAnswers(m.lang, s, a, m.target); msg != "" {
		return field, msg
	}
	if s == scrUser {
		pw := m.forms[s].Get("pw").In.Value()
		if msg := passwordError(m.lang, a, pw, m.forms[s].Get("pw2").In.Value()); msg != "" {
			if len([]rune(pw)) < MinPasswordLen {
				return "pw", msg
			}
			return "pw2", msg
		}
	}
	if s == scrLayout && a.Disk.Encrypt && !m.tpm {
		return "crypt", tr(m.lang, "layout.notpm")
	}
	return "", ""
}

// --- summary -------------------------------------------------------------

func (m *Model) enterSummary() {
	m.raw = m.buildAnswers()
	f := cloneAnswers(m.raw)
	f.ApplyDefaults()
	m.final = &f
	m.confirm = kit.NewInput("", false)
	m.confirm.Focus()
	if err := f.Validate(); err != nil {
		m.msg = tr(m.lang, "err.invalid", strings.ReplaceAll(err.Error(), "\n", "; "))
		return
	}
	if _, err := install.New(m.final, *m.target, nil, nil); err != nil {
		m.msg = tr(m.lang, "err.invalid", err.Error())
	}
}

func (m *Model) summaryKey(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch k.String() {
	case "esc":
		m.scr = m.beside(-1)
		m.focusForm()
		return m, nil
	case "enter":
		v := strings.TrimSpace(m.confirm.Value())
		if v != m.target.Name && v != m.target.Path {
			m.msg = tr(m.lang, "err.confirm", m.target.Name)
			return m, nil
		}
		if err := m.final.Validate(); err != nil {
			m.msg = tr(m.lang, "err.invalid", strings.ReplaceAll(err.Error(), "\n", "; "))
			return m, nil
		}
		return m, m.startInstall()
	}
	var cmd tea.Cmd
	m.confirm, cmd = m.confirm.Update(k)
	return m, cmd
}

// --- progress ------------------------------------------------------------

func (m *Model) startInstall() tea.Cmd {
	m.scr = scrProgress
	m.logLines, m.stepLine, m.err, m.hash, m.recovery = nil, "", nil, "", ""
	m.tasks, m.showLog = install.NewTracker(), false
	m.started = m.opt.Now()
	m.now = m.started
	ch := make(chan tea.Msg, 256)
	m.logCh = ch
	a := m.final
	env := m.env
	go func() {
		w := newLineWriter(ch)
		hash, err := env.Install(context.Background(), a, w)
		w.Flush()
		ch <- doneMsg{hash: hash, err: err}
	}()
	return tea.Batch(m.waitLog(), m.tick())
}

func (m *Model) waitLog() tea.Cmd {
	ch := m.logCh
	if ch == nil {
		return nil
	}
	return func() tea.Msg { return <-ch }
}

func (m *Model) tick() tea.Cmd {
	if m.opt.Tick <= 0 {
		return nil
	}
	return tea.Tick(m.opt.Tick, func(t time.Time) tea.Msg { return tickMsg(t) })
}

const maxLog = 500

func (m *Model) addLog(line string) {
	if strings.HasPrefix(line, "==> ") {
		m.stepLine = strings.TrimPrefix(line, "==> ")
	}
	m.logLines = append(m.logLines, line)
	if len(m.logLines) > maxLog {
		m.logLines = m.logLines[len(m.logLines)-maxLog:]
	}
}

func (m *Model) finish(d doneMsg) {
	m.logCh = nil
	m.err, m.hash = d.err, d.hash
	m.now = m.opt.Now()
	m.scr = scrDone
	m.menuIdx = 0
	switch {
	case d.err != nil:
		m.menu = []string{"back", ActionReboot, ActionPowerOff, ActionMenu}
	case m.opt.DryRun:
		m.menu = []string{"save", ActionReboot, ActionPowerOff, ActionMenu}
	default:
		m.menu = []string{ActionReboot, "save", ActionPowerOff, ActionMenu}
		if m.recovery != "" {
			m.scr = scrKey
			m.confirm = kit.NewInput("", false)
			m.confirm.Width = 12
			m.confirm.Focus()
		}
	}
}

// lineWriter turns the installer output into log lines for the UI. It also
// carries the progress events: Env.Install hands them to Progress when its
// log writer has that method.
type lineWriter struct {
	kit.LineWriter
	ch chan tea.Msg
}

func newLineWriter(ch chan tea.Msg) *lineWriter {
	return &lineWriter{LineWriter: kit.LineWriter{Line: func(s string) { ch <- logMsg(s) }}, ch: ch}
}

// Progress implements ProgressSink.
func (w *lineWriter) Progress(e install.Event) { w.ch <- progMsg(e) }

// ProgressSink is the optional side of the log writer that Env.Install
// passes the progress of every task to (install.Installer.Progress).
type ProgressSink interface {
	Progress(install.Event)
}

var _ io.Writer = (*lineWriter)(nil)

// --- done, save, quit ----------------------------------------------------

func (m *Model) doneKey(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	if k.String() != "enter" {
		m.menuIdx = kit.Move(m.menuIdx, len(m.menu), k.String())
		return m, nil
	}
	switch a := m.menu[m.menuIdx]; a {
	case "back":
		m.scr = scrSummary
		m.enterSummary()
	case "save":
		m.scr = scrSave
		m.saves = m.env.SaveTargets(m.target.Path)
		m.saveIdx = 0
	default:
		m.action = a
		return m, tea.Quit
	}
	return m, nil
}

// SavedAnswers is the repeat-install answer file: what the user entered,
// with the yescrypt hash instead of the password when the install made one.
func (m *Model) SavedAnswers() ([]byte, bool) {
	return AnswerFile(m.raw, m.hash)
}

func (m *Model) saveKey(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch k.String() {
	case "esc":
		m.scr = scrDone
	case "r", "R", "к", "К":
		m.saves = m.env.SaveTargets(m.target.Path)
		m.saveIdx = 0
	case "enter":
		if len(m.saves) == 0 {
			return m, nil
		}
		data, _ := m.SavedAnswers()
		where, err := m.env.Save(context.Background(), m.saves[m.saveIdx], data)
		if err != nil {
			m.msg = tr(m.lang, "save.failed", err.Error())
		} else {
			m.msg = tr(m.lang, "save.ok", where)
		}
	default:
		m.saveIdx = kit.Move(m.saveIdx, len(m.saves), k.String())
	}
	return m, nil
}

var quitMenu = []string{"continue", ActionReboot, ActionPowerOff, ActionMenu}

// biosMenu has no way on: UEFI is turned on while the computer is off.
var biosMenu = []string{ActionPowerOff, ActionReboot, ActionMenu}

func (m *Model) quitItems() []string {
	if m.opt.BIOS {
		return biosMenu
	}
	return quitMenu
}

func (m *Model) quitKey(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch k.String() {
	case "esc":
		m.quitOpen = false
	case "enter":
		m.quitOpen = false
		if a := m.quitItems()[m.quitIdx]; a != "continue" {
			m.action = a
			return m, tea.Quit
		}
	default:
		m.quitIdx = kit.Move(m.quitIdx, len(m.quitItems()), k.String())
	}
	return m, nil
}
