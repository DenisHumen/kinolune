// SPDX-License-Identifier: MPL-2.0

// Package ui is the terminal interface of a Kinolune OS server (DIST-039):
// the same sections and actions as the web interface, over the same API. It
// decides nothing itself: the server checks every request again.
//
// A screen is a page: a list of rows, some of which can be chosen. The full
// screen (View) and the plain mode (package plain) draw the same rows.
package ui

import (
	"context"
	"errors"
	"math"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/i18n"
)

// Options are what the program was started with.
type Options struct {
	Client *client.Client
	Lang   string // one of i18n.Langs
	User   string // the name in the log-in form
	// Addr is the address of the server shown in the header.
	Addr func() string
	// ASCII: the terminal has no UTF-8.
	ASCII bool
	// Console: the terminal is the server's own screen, with its small font.
	Console bool
	// Kiosk: the server's own screen (tty1). Leaving returns to the log-in.
	Kiosk bool
	// Still: no ticks and no held-key guard (plain mode).
	Still bool
	// Ctx ends the running requests with the program.
	Ctx context.Context
	Now func() time.Time
}

// Limits of the screen.
const (
	minW, minH = 80, 24
	menuW      = 24
	bodyW      = 54
	idleLimit  = 10 * time.Minute
	heldKey    = 300 * time.Millisecond
	retryEvery = 5 * time.Second
)

// Sections of the menu, in order.
const (
	secOverview = iota
	secStorage
	secShares
	secServices
	secNetwork
	secUpdates
	secUsers
	secJournal
	secPower
	numSections
)

var sectionNames = [numSections]string{"tab.summary", "tree.storage", "tree.shares", "tree.services", "tree.network",
	"tab.updates", "tab.users", "sys.journal_tab", "task.power"}

// Model is the whole program.
type Model struct {
	o    Options
	c    *client.Client
	d    *i18n.Dict
	w, h int
	info client.Info

	src map[string]*source
	// gen counts the sessions: an answer to a request of an earlier session
	// is dropped.
	gen int

	login *loginState // nil while somebody is logged in
	down  bool        // alpha-admin does not answer
	tried time.Time   // the last attempt to reach it
	probe bool        // an attempt is running

	sec    int
	inMenu bool
	stacks [numSections][]*page
	help   bool
	quit   *page // the question about leaving

	msg     string
	msgBad  bool
	busy    bool // a change is on its way
	ops     []*operation
	lastKey time.Time
	hits    []hit
	done    bool
}

// operation is a request that works for minutes.
type operation struct {
	title func() string
	since time.Time
}

// then is the answer of a command: it runs inside Update.
type then struct {
	gen int
	// always: also after the session ended (an operation of an earlier one).
	always bool
	fn     func() tea.Cmd
}

type tickMsg struct{}

// New makes the program; it starts with the log-in.
func New(o Options) *Model {
	if o.Now == nil {
		o.Now = time.Now
	}
	if o.Ctx == nil {
		o.Ctx = context.Background()
	}
	if o.Addr == nil {
		o.Addr = func() string { return "" }
	}
	m := &Model{o: o, c: o.Client, w: minW, h: minH, src: map[string]*source{}, inMenu: true, lastKey: o.Now()}
	m.setLang(o.Lang)
	m.toLogin("", false)
	return m
}

func (m *Model) setLang(lang string) {
	if m.o.ASCII {
		lang = "en" // no Cyrillic without UTF-8
	}
	d, ok := i18n.Load(lang)
	if !ok {
		d, _ = i18n.Load("en")
	}
	m.d = d
}

func (m *Model) t(key string, kv ...any) string        { return m.d.T(key, kv...) }
func (m *Model) n(key string, n int, kv ...any) string { return m.d.N(key, n, kv...) }

// Done tells that the person left the program.
func (m *Model) Done() bool { return m.done }

// Working tells that a request of minutes is still running.
func (m *Model) Working() bool { return len(m.ops) > 0 }

// Init implements tea.Model.
func (m *Model) Init() tea.Cmd {
	return tea.Batch(m.reach(), m.tick())
}

func (m *Model) tick() tea.Cmd {
	if m.o.Still {
		return nil
	}
	return tea.Tick(time.Second, func(time.Time) tea.Msg { return tickMsg{} })
}

// reach asks for the version and the name, which need no log-in; it also
// tells whether alpha-admin answers.
func (m *Model) reach() tea.Cmd {
	if m.probe {
		return nil
	}
	m.probe = true
	m.tried = m.o.Now()
	return func() tea.Msg {
		var info client.Info
		err := m.c.Get(m.o.Ctx, "/info", &info)
		return then{always: true, fn: func() tea.Cmd {
			m.probe = false
			if err != nil {
				m.down = true
				return nil
			}
			m.info = info
			if m.down {
				m.down = false
				for _, s := range m.src {
					s.at = time.Time{}
				}
			}
			return m.refresh(false)
		}}
	}
}

// Update implements tea.Model.
func (m *Model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case then:
		if !msg.always && msg.gen != m.gen {
			return m, nil
		}
		return m, msg.fn()
	case tickMsg:
		return m, tea.Batch(m.onTick(), m.tick())
	case tea.WindowSizeMsg:
		m.w, m.h = msg.Width, msg.Height
		if m.w <= 0 || m.h <= 0 {
			m.w, m.h = minW, minH // a serial port does not tell its size
		}
		return m, nil
	case kit.RepaintMsg:
		return m, tea.ClearScreen
	case tea.KeyMsg:
		m.lastKey = m.o.Now()
		return m, m.onKey(msg)
	case tea.MouseMsg:
		if msg.Action != tea.MouseActionMotion {
			m.lastKey = m.o.Now()
		}
		return m, m.onMouse(msg)
	}
	return m, nil
}

func (m *Model) onTick() tea.Cmd {
	now := m.o.Now()
	if m.down {
		if now.Sub(m.tried) >= retryEvery {
			return m.reach()
		}
		return nil
	}
	if m.login != nil {
		return nil
	}
	if now.Sub(m.lastKey) >= idleLimit {
		if len(m.ops) > 0 {
			m.toLogin("tui.locked", true)
			return nil
		}
		return m.leave("login.expired")
	}
	return m.refresh(false)
}

// do runs work outside Update and after inside it, unless the session ended.
func (m *Model) do(work func(ctx context.Context) error, after func(err error) tea.Cmd) tea.Cmd {
	gen, ctx := m.gen, m.o.Ctx
	return func() tea.Msg {
		err := work(ctx)
		return then{gen: gen, fn: func() tea.Cmd { return after(err) }}
	}
}

// change sends one changing request. Meanwhile no other can be sent; an
// error is shown and nothing is repeated.
func (m *Model) change(method, path string, body, out any, ok func() tea.Cmd) tea.Cmd {
	return m.changeOr(method, path, body, out, ok, nil)
}

// changeOr is change with an own answer to an error; bad returns false for
// the errors it leaves to the common handling.
func (m *Model) changeOr(method, path string, body, out any, ok func() tea.Cmd, bad func(err error) (tea.Cmd, bool)) tea.Cmd {
	if m.busy {
		return nil
	}
	m.busy = true
	m.msg = ""
	return m.do(func(ctx context.Context) error { return m.c.Change(ctx, method, path, body, out) }, func(err error) tea.Cmd {
		m.busy = false
		if err != nil {
			if bad != nil {
				if cmd, done := bad(err); done {
					return cmd
				}
			}
			return m.fail(err)
		}
		var cmd tea.Cmd
		if ok != nil {
			cmd = ok()
		}
		return tea.Batch(cmd, m.refresh(true))
	})
}

// long runs a request of minutes; the person may go on elsewhere.
func (m *Model) long(title func() string, work func(ctx context.Context) error, after func(err error) tea.Cmd) tea.Cmd {
	op := &operation{title: title, since: m.o.Now()}
	m.ops = append(m.ops, op)
	ctx := m.o.Ctx
	return func() tea.Msg {
		err := work(ctx)
		return then{always: true, fn: func() tea.Cmd {
			for i, x := range m.ops {
				if x == op {
					m.ops = append(m.ops[:i:i], m.ops[i+1:]...)
					break
				}
			}
			return after(err)
		}}
	}
}

// fail shows an error of an action.
func (m *Model) fail(err error) tea.Cmd {
	switch code := client.Code(err); {
	case errors.Is(err, client.ErrDown):
		m.down = true
		m.tried = m.o.Now()
		return nil
	case code == "unauthorized", code == "csrf":
		m.toLogin("login.expired", false)
		return nil
	}
	m.say(m.errText(err), true)
	return nil
}

// errText is what happened and what to do, in the person's language.
func (m *Model) errText(err error) string {
	if errors.Is(err, client.ErrTimeout) {
		return m.t("tui.unsure")
	}
	if errors.Is(err, client.ErrDown) {
		return m.t("tui.down")
	}
	var e *client.Error
	if !errors.As(err, &e) {
		return m.t("err.system")
	}
	if !m.d.Has("err." + e.Code) {
		return m.t("tui.err_code", "code", e.Code)
	}
	s := m.t("err." + e.Code)
	if e.Retry > 0 {
		s += " " + m.t("err.retry_in", "s", int(math.Ceil(e.Retry.Seconds())))
	}
	return s
}

func (m *Model) say(s string, bad bool) { m.msg, m.msgBad = s, bad }

// leave closes the session on the server and returns to the log-in.
func (m *Model) leave(why string) tea.Cmd {
	m.toLogin(why, false)
	return func() tea.Msg {
		m.c.Logout(m.o.Ctx)
		return nil
	}
}

// exit is the end of the program; on the server's screen the end of the
// session only.
func (m *Model) exit() tea.Cmd {
	if m.o.Kiosk {
		return m.leave("")
	}
	m.done = true
	return tea.Quit
}

// --- pages ------------------------------------------------------------------

// page is one screen of a section.
type page struct {
	title func() string
	right func() string // at the end of the title line
	rows  func() []row
	needs []string // sources to keep fresh
	form  *kit.Form
	focus string // id of the chosen row
	top   int    // the first line shown
	wide  bool   // without the menu (journal)
	// confirm: what happens cannot be undone by pressing a key again. Keys
	// held since the last screen and mouse clicks do nothing here.
	confirm bool
	born    time.Time
	key     func(k string) (tea.Cmd, bool)
	// opened runs when the page comes up; back replaces Esc.
	opened func() tea.Cmd
	back   func() tea.Cmd
	hint   string // key of more keys for the last line
	reset  func() // forgets what was typed
}

// row is a line of a page. A row with an id can be chosen.
type row struct {
	id   string
	text string
	bold bool
	dim  bool
	verb string // what Enter does, a tui.k.* key
	act  func() tea.Cmd
	// toggle is what Space does (Enter too).
	toggle func() tea.Cmd
	field  *kit.Field
	label  int // width of the field's label column
}

func (m *Model) page() *page {
	if m.login != nil {
		return m.login.page
	}
	if m.quit != nil {
		return m.quit
	}
	st := m.stacks[m.sec]
	if len(st) == 0 {
		st = []*page{m.root(m.sec)}
		m.stacks[m.sec] = st
	}
	return st[len(st)-1]
}

func (m *Model) root(sec int) *page {
	switch sec {
	case secStorage:
		return m.storagePage()
	case secShares:
		return m.sharesPage()
	case secServices:
		return m.servicesPage()
	case secNetwork:
		return m.networkPage()
	case secUpdates:
		return m.updatesPage()
	case secUsers:
		return m.usersPage()
	case secJournal:
		return m.journalsPage()
	case secPower:
		return m.powerPage()
	}
	return m.overviewPage()
}

// push opens a page above the current one of the section.
func (m *Model) push(p *page) tea.Cmd {
	m.page()
	p.born = m.o.Now()
	m.stacks[m.sec] = append(m.stacks[m.sec], p)
	m.inMenu = false
	m.msg = ""
	var cmd tea.Cmd
	if p.opened != nil {
		cmd = p.opened()
	}
	return tea.Batch(cmd, m.refresh(false))
}

// pop closes the top page of the section.
func (m *Model) pop() {
	if st := m.stacks[m.sec]; len(st) > 1 {
		m.close(st[len(st)-1])
	}
	m.msg = ""
}

// close removes p and what is above it, wherever it is.
func (m *Model) close(p *page) {
	for i, st := range m.stacks {
		for j, x := range st {
			if x == p && j > 0 {
				for _, y := range st[j:] {
					if y.reset != nil {
						y.reset()
					}
				}
				m.stacks[i] = st[:j:j]
				return
			}
		}
	}
}

// forget wipes what was typed in the forms of a section.
func (m *Model) forget(sec int) {
	for _, p := range m.stacks[sec] {
		if p.reset != nil {
			p.reset()
		}
	}
}

// goTo opens a section from its first page.
func (m *Model) goTo(sec int, p *page) tea.Cmd {
	m.sec = sec
	m.forget(sec)
	m.stacks[sec] = []*page{m.root(sec)}
	m.inMenu = p == nil
	m.msg = ""
	if p != nil {
		return m.push(p)
	}
	return m.refresh(false)
}

// chosen returns the rows of p and the index of the focused one, -1 when
// nothing can be chosen.
func (m *Model) chosen(p *page) ([]row, int) {
	rows := p.rows()
	first := -1
	for i, r := range rows {
		if r.id == "" {
			continue
		}
		if r.id == p.focus {
			first = i
			break
		}
		if first < 0 {
			first = i
		}
	}
	if first >= 0 {
		p.focus = rows[first].id
	}
	for i, r := range rows {
		if r.field != nil && r.field.Kind == kit.Text {
			if i == first {
				r.field.In.Focus()
			} else {
				r.field.In.Blur()
			}
		}
	}
	return rows, first
}

// step moves the focus by n choosable rows; without a next one the page
// scrolls.
func (m *Model) step(p *page, n int) {
	rows, at := m.chosen(p)
	dir := 1
	if n < 0 {
		dir, n = -1, -n
	}
	moved := false
	for i := at + dir; at >= 0 && i >= 0 && i < len(rows) && n > 0; i += dir {
		if rows[i].id != "" {
			p.focus = rows[i].id
			moved = true
			n--
		}
	}
	if !moved {
		p.top += dir * max(n, 1)
	}
}

// --- keys -------------------------------------------------------------------

// layout maps the letters of a Cyrillic keyboard to the keys they sit on.
var layout = map[string]string{"у": "e", "а": "f", ".": "/", ",": "?", "У": "e", "А": "f", "E": "e", "F": "f"}

func (m *Model) onKey(k tea.KeyMsg) tea.Cmd {
	s := k.String()
	if s == "ctrl+c" {
		return m.askQuit()
	}
	if s == "f2" {
		m.nextLang()
		return nil
	}
	if m.down && m.quit == nil {
		if s == "enter" || s == "f5" {
			return m.reach()
		}
		return nil
	}
	if m.help {
		m.help = false
		return nil
	}
	p := m.page()
	if s == "f1" {
		m.help = true
		return nil
	}
	if s == "f5" && m.login == nil {
		m.msg = ""
		return m.refresh(true)
	}
	if m.inMenu && m.login == nil && m.quit == nil {
		return m.menuKey(s)
	}
	rows, at := m.chosen(p)
	var r row
	if at >= 0 {
		r = rows[at]
	}
	typing := r.field != nil && r.field.Kind == kit.Text
	if p.key != nil {
		q := s
		if x, ok := layout[s]; ok {
			q = x
		}
		if cmd, ok := p.key(q); ok {
			return cmd
		}
	}
	switch s {
	case "up", "shift+tab":
		m.step(p, -1)
		return nil
	case "down", "tab":
		m.step(p, 1)
		return nil
	case "pgup":
		m.step(p, -m.bodyH())
		return nil
	case "pgdown":
		m.step(p, m.bodyH())
		return nil
	case "home", "end":
		if typing {
			break
		}
		if s == "home" {
			p.top = 0
			m.step(p, -len(rows))
		} else {
			m.step(p, len(rows))
		}
		return nil
	case "esc":
		return m.goBack(p)
	case "left":
		if r.field == nil {
			return m.goBack(p)
		}
	case "enter":
		return m.press(p, r)
	case "right":
		if r.field == nil {
			return m.press(p, r)
		}
	case " ":
		if r.toggle != nil {
			return m.press(p, r)
		}
	case "?", ",":
		if !typing {
			m.help = true
			return nil
		}
	}
	if r.field != nil && !m.busy {
		m.msg = ""
		return r.field.Update(k)
	}
	return nil
}

// press is Enter on a row.
func (m *Model) press(p *page, r row) tea.Cmd {
	if p.confirm && !m.o.Still && m.o.Now().Sub(p.born) < heldKey {
		return nil // still the key of the last screen
	}
	if m.busy {
		return nil
	}
	switch {
	case r.toggle != nil:
		m.msg = ""
		return r.toggle()
	case r.act != nil:
		m.msg = ""
		return r.act()
	case r.field != nil:
		m.step(p, 1)
	}
	return nil
}

func (m *Model) goBack(p *page) tea.Cmd {
	switch {
	case m.quit != nil:
		m.quit = nil
	case m.login != nil:
	case p.back != nil:
		return p.back()
	case len(m.stacks[m.sec]) > 1:
		m.pop()
	default:
		m.inMenu = true
		m.msg = ""
	}
	return nil
}

func (m *Model) menuKey(s string) tea.Cmd {
	to := m.sec
	switch s {
	case "up", "shift+tab", "down", "tab", "home", "end":
		to = kit.Move(m.sec, numSections, s)
	case "enter", "right":
		if p := m.page(); p != nil {
			p.born = m.o.Now()
		}
		m.inMenu = false
		m.msg = ""
		return m.refresh(false)
	case "?", ",":
		m.help = true
		return nil
	default:
		if len(s) == 1 && s[0] >= '1' && s[0] < '1'+numSections {
			to = int(s[0] - '1')
		}
	}
	if to != m.sec {
		m.sec = to
		m.msg = ""
	}
	return m.refresh(false)
}

func (m *Model) nextLang() {
	if m.o.ASCII {
		m.say(m.t("tui.lang_ascii"), false)
		return
	}
	for i, l := range i18n.Langs {
		if l == m.d.Lang {
			m.setLang(i18n.Langs[(i+1)%len(i18n.Langs)])
			break
		}
	}
	m.msg = ""
}

// askQuit is the question behind Ctrl+C.
func (m *Model) askQuit() tea.Cmd {
	if m.quit != nil {
		return nil
	}
	if m.login != nil && !m.login.locked {
		if m.o.Kiosk {
			return nil
		}
		return m.exit()
	}
	m.help = false
	m.quit = m.confirmPage(func() string { return m.t("tui.quit_q") }, func() []string {
		if len(m.ops) > 0 {
			return []string{m.t("tui.quit_busy")}
		}
		return []string{m.t("tui.quit_text")}
	}, func() string { return m.t("tui.quit_ok") }, func() tea.Cmd {
		m.quit = nil
		return m.exit()
	})
	m.quit.back = nil
	m.quit.born = m.o.Now()
	return nil
}

// --- mouse ------------------------------------------------------------------

// hit is a line of the screen that can be clicked: a section or a row.
type hit struct {
	y       int
	x0, x1  int
	section int // -1: a row
	id      string
}

func (m *Model) onMouse(e tea.MouseMsg) tea.Cmd {
	if e.Action != tea.MouseActionPress || m.help || m.down {
		return nil
	}
	p := m.page()
	switch e.Button {
	case tea.MouseButtonWheelUp, tea.MouseButtonWheelDown:
		n := 1
		if e.Button == tea.MouseButtonWheelUp {
			n = -1
		}
		if !m.inMenu || m.login != nil || m.quit != nil {
			m.step(p, n)
		}
	case tea.MouseButtonLeft:
		for _, h := range m.hits {
			if e.Y != h.y || e.X < h.x0 || e.X >= h.x1 {
				continue
			}
			if h.section >= 0 {
				if m.inMenu && h.section == m.sec {
					return m.menuKey("enter")
				}
				m.sec, m.inMenu, m.msg = h.section, true, ""
				return m.refresh(false)
			}
			again := !m.inMenu && p.focus == h.id
			p.focus, m.inMenu = h.id, false
			if !again || p.confirm {
				return nil
			}
			rows, at := m.chosen(p)
			if at >= 0 && rows[at].field == nil {
				return m.press(p, rows[at])
			}
			if at >= 0 && rows[at].field.Kind != kit.Text {
				return rows[at].field.Update(tea.KeyMsg{Type: tea.KeySpace, Runes: []rune{' '}})
			}
			return nil
		}
	}
	return nil
}

// --- common pages -----------------------------------------------------------

// confirmPage asks before what a key press cannot undo: «Отмена» is chosen.
func (m *Model) confirmPage(title func() string, body func() []string, ok func() string, run func() tea.Cmd) *page {
	p := &page{title: title, confirm: true}
	p.rows = func() []row {
		var rows []row
		for i, s := range body() {
			if i > 0 {
				rows = append(rows, row{})
			}
			rows = append(rows, m.para(s)...)
		}
		return append(rows, row{},
			row{id: "cancel", text: m.t("common.cancel"), verb: "tui.k.run", act: func() tea.Cmd { return m.goBack(p) }},
			row{id: "ok", text: ok(), verb: "tui.k.run", act: run})
	}
	return p
}

// para is a paragraph.
func (m *Model) para(s string) []row {
	var out []row
	for _, l := range kit.Wrap(m.a(s), bodyW) {
		out = append(out, row{text: l})
	}
	return out
}

// indented is a paragraph two cells to the right, dim.
func (m *Model) indented(s string) []row {
	var out []row
	for _, l := range kit.Wrap(m.a(s), bodyW-2) {
		out = append(out, row{text: "  " + l, dim: true})
	}
	return out
}

// a replaces signs and frames where the terminal has no UTF-8.
func (m *Model) a(s string) string {
	if m.o.ASCII {
		return kit.ASCII(s)
	}
	return s
}

// button is a row that does something.
func button(id, text, verb string, act func() tea.Cmd) row {
	return row{id: id, text: text, verb: verb, act: act}
}

// more marks a row that opens another screen before anything happens.
func more(s string) string { return strings.TrimRight(s, ".…") + "…" }
