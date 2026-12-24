// SPDX-License-Identifier: MPL-2.0

// Package plain is the terminal interface without a full screen: lines and
// numbers, for a screen reader, a terminal without control sequences and
// NO_COLOR. It shows the pages of package ui.
package plain

import (
	"errors"
	"fmt"
	"io"
	"regexp"
	"strconv"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/ui"
)

// IO is where the person is.
type IO struct {
	Out io.Writer
	// Line reads a line; Secret one that is not shown.
	Line, Secret func() (string, error)
	// User is the name for the first try, if it is known.
	User string
	// After is time.After, for the tests.
	After func(time.Duration) <-chan time.Time
}

type program struct {
	*ui.Model
	IO
}

// Run talks to the person until they leave or the input ends.
func Run(m *ui.Model, at IO) error {
	if at.After == nil {
		at.After = time.After
	}
	p := &program{m, at}
	p.run(m.Init())
	p.print(m.Header())
	err := p.loop()
	m.Close()
	if errors.Is(err, io.EOF) {
		return nil
	}
	return err
}

// run does everything a command starts, one after another.
func (p *program) run(cmd tea.Cmd) {
	if cmd == nil {
		return
	}
	switch msg := cmd().(type) {
	case nil, tea.QuitMsg:
	case tea.BatchMsg:
		for _, c := range msg {
			p.run(c)
		}
	default:
		_, next := p.Update(msg)
		p.run(next)
	}
}

var gaps = regexp.MustCompile(` {2,}`)

func (p *program) print(s string) {
	fmt.Fprintln(p.Out, gaps.ReplaceAllString(p.Shown(strings.TrimSpace(s)), "  "))
}

// errIdle: the session ended because nobody answered.
var errIdle = errors.New("idle")

// read waits for a line. In a session it waits as long as the full screen
// does; an answer that comes later is not one to the question any more.
func (p *program) read(from func() (string, error)) (string, error) {
	if !p.LoggedIn() {
		return from()
	}
	type answer struct {
		s   string
		err error
	}
	late := p.After(p.IdleIn())
	got := make(chan answer, 1)
	go func() {
		s, err := from()
		got <- answer{s, err}
	}()
	select {
	case a := <-got:
		if a.err != nil {
			return "", a.err
		}
		if p.Idle() { // the machine slept, and the timer with it
			p.run(p.Expire())
			return "", errIdle
		}
		p.Touch()
		return a.s, nil
	case <-late:
		p.run(p.Expire())
		p.print("")
		p.say()
		p.print(p.Text("tui.p.enter"))
		if a := <-got; a.err != nil {
			return "", a.err
		}
		return "", errIdle
	}
}

func (p *program) loop() error {
	for !p.Done() {
		var err error
		switch {
		case p.Down():
			err = p.down()
		case !p.LoggedIn():
			err = p.login()
		case p.InMenu():
			err = p.menu()
		default:
			err = p.page()
		}
		if err != nil && !errors.Is(err, errIdle) {
			return err
		}
	}
	return nil
}

func (p *program) say() {
	if s := p.Message(); s != "" {
		p.print(s)
	}
}

// ask reads a number from 0 to n.
func (p *program) ask(n int) (int, error) {
	for {
		fmt.Fprint(p.Out, p.Shown(p.Text("tui.p.number"))+": ")
		s, err := p.read(p.Line)
		if err != nil {
			return 0, err
		}
		if i, err := strconv.Atoi(strings.TrimSpace(s)); err == nil && i >= 0 && i <= n {
			return i, nil
		}
		p.print(p.Text("tui.p.bad"))
	}
}

func (p *program) option(i int, s string) { p.print(strconv.Itoa(i) + ") " + s) }

func (p *program) down() error {
	p.print("")
	p.print(p.Text("tui.down") + ". " + p.Text("tui.down_text"))
	p.option(1, p.Text("common.retry"))
	p.option(0, p.Text("tui.quit_ok"))
	i, err := p.ask(1)
	if err != nil {
		return err
	}
	if i == 0 {
		return io.EOF
	}
	p.run(p.Init())
	return nil
}

func (p *program) login() error {
	p.print("")
	p.print(p.Text("tui.login.title"))
	p.say()
	_, lines := p.Page()
	for _, l := range lines {
		if !l.Input {
			continue
		}
		if l.Text, _, _ = strings.Cut(l.Text, ":"); !l.Secret && p.User != "" {
			p.print(l.Text + ": " + p.User)
			p.Fill(l.ID, p.User)
			p.User = "" // the next try may be somebody else
			continue
		}
		if err := p.fill(l); err != nil {
			return err
		}
	}
	p.run(p.Choose("password"))
	return nil
}

func (p *program) fill(l ui.Line) error {
	label, _, _ := strings.Cut(l.Text, ":")
	fmt.Fprint(p.Out, p.Shown(label)+": ")
	from := p.Line
	if l.Secret {
		from = p.Secret
	}
	s, err := p.read(from)
	if err != nil {
		return err
	}
	if !l.Secret {
		s = strings.TrimSpace(s)
	}
	p.Fill(l.ID, s)
	return nil
}

func (p *program) menu() error {
	p.print("")
	p.say()
	for i, s := range p.Sections() {
		p.option(i+1, s)
	}
	p.option(0, p.Text("tui.quit_ok"))
	i, err := p.ask(len(p.Sections()))
	if err != nil {
		return err
	}
	if i == 0 {
		return io.EOF
	}
	p.run(p.Section(i - 1))
	return nil
}

func (p *program) page() error {
	p.run(p.Refresh())
	if p.Down() || !p.LoggedIn() {
		return nil
	}
	title, lines := p.Page()
	p.print("")
	p.print(title)
	var choices []ui.Line
	blank := true
	for _, l := range lines {
		switch {
		case l.ID != "":
			choices = append(choices, l)
			p.option(len(choices), l.Text)
		case l.Text != "":
			p.print(l.Text)
		case !blank:
			p.print("")
		}
		blank = l.Text == ""
	}
	p.option(0, p.Text("tui.p.back"))
	p.say()
	i, err := p.ask(len(choices))
	if err != nil {
		return err
	}
	if i == 0 {
		p.run(p.Back())
		return nil
	}
	l := choices[i-1]
	if l.Input {
		return p.fill(l)
	}
	cmd := p.Choose(l.ID)
	if p.Working() {
		// It takes minutes: say so before waiting for it.
		_, lines := p.Page()
		for _, l := range lines {
			if l.ID == "" && l.Text != "" {
				p.print(l.Text)
			}
		}
	}
	p.run(cmd)
	return nil
}
