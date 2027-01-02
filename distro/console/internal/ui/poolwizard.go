// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"context"
	"errors"
	"net/url"
	"regexp"
	"slices"
	"strings"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// poolNameRE is what the server accepts (storage.ValidName), told before it
// is asked.
var poolNameRE = regexp.MustCompile(`^[a-z][a-z0-9]{0,15}$`)

// goalNeeds is the smallest number of disks of a goal (storage.Compute): only
// to say in words why the server refused a plan.
var goalNeeds = map[string]int{"max_space": 1, "mirror": 2, "balanced": 2, "safe": 3, "archive": 2}

// sameNames tells whether typed names exactly the disks, in any order.
func sameNames(typed string, names []string) bool {
	got := strings.FieldsFunc(typed, func(r rune) bool { return r == ' ' || r == ',' || r == ';' })
	for i := range got {
		got[i] = shortDev(got[i])
	}
	want := slices.Clone(names)
	slices.Sort(got)
	slices.Sort(want)
	return len(want) > 0 && slices.Equal(got, want)
}

// eraseForm is what the person gives before disks are erased: the names of
// the disks and the administrator's password.
func eraseForm(label string, before ...*kit.Field) *kit.Form {
	return &kit.Form{Fields: append(before, textField("disks", label, false), textField("password", "users.your_password", true))}
}

// textField is an input of the width the pages have room for.
func textField(id, label string, secret bool) *kit.Field {
	in := kit.NewInput("", secret)
	in.Width = 24
	return &kit.Field{ID: id, Label: label, In: in}
}

// formRows draws the fields of f.
func (m *Model) formRows(f *kit.Form) []row {
	w := f.LabelWidth(func(k string) string { return m.a(m.t(k)) })
	var out []row
	for _, x := range f.Visible() {
		out = append(out, row{id: x.ID, field: x, label: w, text: m.t(x.Label)})
	}
	return out
}

func wipe(f *kit.Form, ids ...string) {
	for _, id := range ids {
		f.Get(id).In.SetValue("")
	}
}

// refuse shows what is missing in a form and moves the focus there.
func (m *Model) refuse(p *page, field, text string) tea.Cmd {
	p.focus = field
	m.say(text, true)
	return nil
}

// badPassword wipes the administrator's password after a refusal; when it
// was the wrong one, the focus returns to it. The rest of the form stays.
func (m *Model) badPassword(p *page) func(error) (tea.Cmd, bool) {
	return func(err error) (tea.Cmd, bool) {
		wipe(p.form, "password")
		if client.Code(err) == "wrong_admin_password" {
			return m.refuse(p, "password", m.errText(err)), true
		}
		return nil, false
	}
}

// serialEnd tells two disks of one model apart.
func (m *Model) serialEnd(id string) string {
	d, found := m.driveByID(id)
	if !found || d.Serial == "" {
		return ""
	}
	r := []rune(d.Serial)
	return "S/N …" + string(r[max(0, len(r)-4):])
}

// contents is what is on a disk now, file system by file system.
func (m *Model) contents(c client.Candidate) string {
	d, _ := m.driveByID(c.ID)
	var parts []string
	for _, b := range d.Blocks {
		if b.FSType == "" {
			continue
		}
		s := b.FSType
		if b.Label != "" {
			s += " " + m.t("tui.quoted", "s", b.Label)
		}
		parts = append(parts, s)
	}
	switch {
	case c.Copies:
		return m.t("pool.has_copies")
	case len(parts) > 0:
		return strings.Join(parts, ", ")
	case c.HasData:
		return m.t("pool.has_data")
	}
	return m.t("tui.disk_empty")
}

// askCopies is one more question before disks with backup copies are erased
// (DIST-027), false when there are none among them; run does it.
func (m *Model) askCopies(list []client.Candidate, run func() tea.Cmd) (tea.Cmd, bool) {
	var old []string
	for _, c := range list {
		if c.Copies {
			old = append(old, strings.TrimSpace(shortDev(c.Device)+" "+c.Model))
		}
	}
	if len(old) == 0 {
		return nil, false
	}
	var p *page
	p = m.confirmPage(func() string { return m.t("pool.copies_title") },
		func() []string { return []string{m.t("pool.copies_text", "disks", strings.Join(old, ", "))} },
		func() string { return m.t("pool.copies_erase") },
		func() tea.Cmd { m.close(p); return run() })
	return m.push(p), true
}

// newPool is what the three steps fill in.
type newPool struct {
	ids   []string // of the picked candidates
	goal  string
	crypt bool // encrypt the disks
	plans map[string]*client.PlanAnswer
	errs  map[string]error
	seq   int
}

func (w *newPool) toggle(id string) {
	if i := slices.Index(w.ids, id); i >= 0 {
		w.ids = slices.Delete(w.ids, i, i+1)
	} else {
		w.ids = append(w.ids, id)
	}
}

// picked are the picked disks the server still offers.
func (m *Model) picked(w *newPool) []client.Candidate {
	var out []client.Candidate
	if st := data[client.Storage](m, "storage"); st != nil {
		for _, c := range st.Disks {
			if slices.Contains(w.ids, c.ID) {
				out = append(out, c)
			}
		}
	}
	return out
}

func devNames(list []client.Candidate) []string {
	out := make([]string, len(list))
	for i, c := range list {
		out[i] = shortDev(c.Device)
	}
	return out
}

func (m *Model) stepOf(n int) func() string {
	return func() string { return m.t("tui.step", "n", n, "of", 3) }
}

func (m *Model) newPoolTitle() string { return m.t("tui.new_pool") }

// wizard is step 1: the disks.
func (m *Model) wizard() *page {
	w := &newPool{goal: "mirror"}
	p := &page{title: m.newPoolTitle, right: m.stepOf(1), needs: []string{"storage", "disks"}, form: &kit.Form{}}
	p.rows = func() []row {
		if x := m.waiting("storage", "disks"); x != nil {
			return x
		}
		rows := append(m.para(m.t("pool.pick_disks")), row{})
		for _, c := range data[client.Storage](m, "storage").Disks {
			box, tail := "[ ] ", ""
			if slices.Contains(w.ids, c.ID) {
				box = "[x] "
			}
			if c.HasData {
				tail = m.t("tui.has_data")
			}
			rows = append(rows, row{id: c.ID, text: box + m.cols(9, shortDev(c.Device), 9, m.bytes(c.Size), 17, c.Model, m.cut(tail, 13)),
				toggle: func() tea.Cmd { w.toggle(c.ID); return nil }})
			rows = append(rows, m.sickRow(c)...)
		}
		rows = append(rows, row{})
		if x := m.sickPick(m.picked(w)...); x != nil {
			rows = append(append(rows, x...), row{})
		}
		rows = append(rows, m.indented(m.t("tui.pick_hint"))...)
		return append(rows, row{}, button("next", m.t("tui.next"), "tui.k.next", func() tea.Cmd {
			if len(m.picked(w)) == 0 {
				m.say(m.t("pool.pick_disks"), true)
				return nil
			}
			return m.push(m.wizardGoal(w))
		}))
	}
	return p
}

// plan asks the server what each goal gives on the picked disks: the program
// computes no capacities.
func (m *Model) plan(w *newPool) tea.Cmd {
	w.seq++
	seq := w.seq
	w.plans, w.errs = map[string]*client.PlanAnswer{}, map[string]error{}
	disks := slices.Clone(w.ids)
	var cmds []tea.Cmd
	for _, goal := range data[client.Storage](m, "storage").Goals {
		out := &client.PlanAnswer{}
		cmds = append(cmds, m.do(func(ctx context.Context) error {
			return m.c.Change(ctx, "POST", "/storage/plan", map[string]any{"goal": goal, "disks": disks}, out)
		}, func(err error) tea.Cmd {
			switch code := client.Code(err); {
			case seq != w.seq:
			case errors.Is(err, client.ErrDown), code == "unauthorized", code == "csrf":
				return m.fail(err)
			case err != nil:
				w.errs[goal] = err
			default:
				w.plans[goal] = out
			}
			return nil
		}))
	}
	return tea.Batch(cmds...)
}

// goalTrouble is why a goal cannot be chosen, "" when it can.
func (m *Model) goalTrouble(w *newPool, goal string) string {
	switch need := goalNeeds[goal]; {
	case w.errs[goal] == nil:
		return ""
	case len(w.ids) < need:
		return m.n("tui.need", need)
	}
	return m.t("tui.goal_failed")
}

// wizardGoal is step 2: what matters more.
func (m *Model) wizardGoal(w *newPool) *page {
	p := &page{title: m.newPoolTitle, right: m.stepOf(2), needs: []string{"storage", "disks"}, form: &kit.Form{}}
	p.opened = func() tea.Cmd { return m.plan(w) }
	if len(w.ids) < goalNeeds[w.goal] {
		w.goal = "max_space"
	}
	p.focus = w.goal
	p.rows = func() []row {
		if x := m.waiting("storage"); x != nil {
			return x
		}
		rows := []row{{text: m.t("pool.goal"), bold: true}, {}}
		for _, g := range data[client.Storage](m, "storage").Goals {
			box := "( ) "
			if g == w.goal {
				box = "(*) "
			}
			size := m.goalTrouble(w, g)
			if a := w.plans[g]; a != nil {
				size = m.bytes(a.Plan.Capacity)
			} else if size == "" {
				size = "…"
			}
			rows = append(rows, row{id: g, text: box + m.cols(20, m.t("pool.goal_"+g), size), toggle: func() tea.Cmd { w.goal = g; return nil }})
		}
		rows = append(rows, row{})
		rows = append(rows, m.indented(m.t("pool.goal_"+w.goal+"_text"))...)
		if a := w.plans[w.goal]; a != nil {
			rows = append(rows, row{})
			rows = append(rows, m.facts(m.t("pool.layout"), m.layoutName(a.Layout))...)
		}
		if m.canEncrypt(w) {
			rows = append(rows, row{}, row{id: "encrypt", text: checkbox(w.crypt, m.t("pool.encrypt")), toggle: func() tea.Cmd { w.crypt = !w.crypt; return nil }})
			rows = append(rows, m.indented(m.t("pool.encrypt_hint"))...)
		}
		return append(rows, row{}, button("next", m.t("tui.next"), "tui.k.next", func() tea.Cmd {
			switch e := m.goalTrouble(w, w.goal); {
			case e != "":
				m.say(e, true)
			case w.plans[w.goal] == nil:
				m.say(m.t("pool.plan_counting"), false)
			default:
				return m.push(m.wizardErase(w))
			}
			return nil
		}))
	}
	return p
}

// canEncrypt tells whether the pool may be encrypted: a media archive may not.
func (m *Model) canEncrypt(w *newPool) bool {
	st := data[client.Storage](m, "storage")
	return st != nil && st.CanEncrypt && w.goal != "archive"
}

// wizardErase is step 3: the name of the pool, the names of the disks and
// the password.
func (m *Model) wizardErase(w *newPool) *page {
	name := textField("name", "tui.pool_name", false)
	name.In.CharLimit = 16
	f := eraseForm("tui.disk_names", name)
	p := &page{title: m.newPoolTitle, right: m.stepOf(3), needs: []string{"storage", "disks"}, form: f}
	p.reset = func() { wipe(f, "disks", "password") }
	p.rows = func() []row {
		if x := m.waiting("storage", "disks"); x != nil {
			return x
		}
		rows := append(m.para(m.t("pool.erase_warning")), row{})
		list := m.picked(w)
		for _, c := range list {
			what := m.contents(c)
			if s := m.sick(c); s != "" {
				what = s + ", " + what
			}
			rows = append(rows, row{text: "  " + m.cols(9, shortDev(c.Device), 9, m.bytes(c.Size), 17, c.Model, m.serialEnd(c.ID))},
				row{text: m.cut("      "+what, bodyW), dim: true})
		}
		fields := m.formRows(f)
		rows = append(rows, row{}, fields[0], row{})
		rows = append(rows, m.para(m.t("tui.type_disks", "names", strings.Join(devNames(list), " ")))...)
		rows = append(rows, fields[1:]...)
		erase := m.t("tui.create_erase")
		if title := f.Value("name"); title != "" {
			erase = m.t("pool.create_named", "name", title)
		}
		if len(rows)+2 > m.bodyH() {
			// The warning at the top is out of sight here.
			rows = append(append(rows, row{}), m.para(m.t("pool.erase_warning"))...)
		}
		return append(rows, row{}, button("go", erase, "tui.k.run", func() tea.Cmd { return m.create(w, p, false) }))
	}
	return p
}

// eraseMistake checks the form before disks are erased: nothing is sent
// until the names match and there is a password.
func (m *Model) eraseMistake(p *page, want []string) (tea.Cmd, bool) {
	switch {
	case !sameNames(p.form.Value("disks"), want):
		return m.refuse(p, "disks", m.t("tui.names_differ", "names", strings.Join(want, " "))), true
	case p.form.Get("password").In.Value() == "":
		return m.refuse(p, "password", m.t("users.password_required")), true
	}
	return nil, false
}

// create sends the form; eraseCopies is the answer to askCopies.
func (m *Model) create(w *newPool, p *page, eraseCopies bool) tea.Cmd {
	name, list := p.form.Value("name"), m.picked(w)
	if !poolNameRE.MatchString(name) {
		return m.refuse(p, "name", m.t("pool.bad_name"))
	}
	_, taken := m.findPool(name)
	if _, archive := m.findArchive(name); taken || archive {
		return m.refuse(p, "name", m.t("pool.name_taken", "name", name))
	}
	if len(list) != len(w.ids) {
		m.say(m.t("tui.disks_changed"), true)
		return nil
	}
	if cmd, wrong := m.eraseMistake(p, devNames(list)); wrong {
		return cmd
	}
	if m.Working() {
		m.say(m.t("err.busy"), true)
		return nil
	}
	body := map[string]any{"name": name, "goal": w.goal, "disks": slices.Clone(w.ids), "admin_password": p.form.Get("password").In.Value()}
	if w.crypt && m.canEncrypt(w) {
		body["encrypt"] = true
	}
	if eraseCopies {
		body["erase_copies"] = true
	} else if cmd, asked := m.askCopies(list, func() tea.Cmd { return m.create(w, p, true) }); asked {
		return cmd
	}
	wipe(p.form, "password")
	since := m.o.Now()
	toList := func() tea.Cmd { return m.goTo(secStorage, nil) }
	run := &page{title: func() string { return m.t("tree.storage") + " / " + name }, back: toList}
	run.rows = func() []row {
		rows := []row{{text: kit.Fit(m.spin()+" "+m.t("task.running"), m.elapsed(since), bodyW), bold: true}, {}}
		rows = append(rows, m.para(m.t("tui.creating", "name", name))...)
		rows = append(rows, row{})
		rows = append(rows, m.para(m.t("tui.creating_stay"))...)
		return append(rows, row{}, button("list", m.t("tui.to_pools"), "tui.k.open", toList))
	}
	show := m.push(run)
	var made keyAnswer
	films := map[string]string{"name": m.t("library.films_folder"), "language": m.d.Lang}
	return tea.Batch(show, m.long(func() string { return m.t("pool.task_create", "name", name) },
		func(ctx context.Context) error {
			if err := m.c.Long(ctx, "POST", "/storage/pools", body, &made); err != nil {
				return err
			}
			// The folder of films and its library; the web page makes them if this fails.
			_ = m.c.Change(ctx, "POST", "/library-films", films, nil)
			return nil
		},
		func(err error) tea.Cmd {
			m.stale("storage", "disks")
			open := slices.Contains(m.stacks[secStorage], run)
			if open {
				m.close(run) // back to the form
			}
			if err != nil {
				if client.Code(err) == "wrong_admin_password" {
					p.focus = "password"
				}
				return tea.Batch(m.fail(err), m.refresh(false))
			}
			if open {
				m.forget(secStorage)
				m.stacks[secStorage] = []*page{m.root(secStorage), m.poolPage(name)}
				if w.goal == "archive" {
					m.stacks[secStorage][1] = m.archivePage(name)
				}
			}
			if made.Key != "" && open {
				m.stacks[secStorage] = append(m.stacks[secStorage], m.keyPage(name, made.Key))
			}
			m.say(m.t("pool.created", "name", name), false)
			if made.Key != "" && !open {
				m.say(m.t("pool.key_missed", "name", name), true)
			}
			return m.refresh(false)
		}))
}

// replacePage puts a new disk in the place of a failed or missing one.
func (m *Model) replacePage(name string) *page {
	f := eraseForm("tui.disk_name")
	pick := ""
	p := &page{title: func() string { return m.t("pool.replace_title", "name", name) }, needs: []string{"storage", "disks"}, form: f}
	p.reset = func() { wipe(f, "disks", "password") }
	p.rows = func() []row {
		if x := m.waiting("storage", "disks"); x != nil {
			return x
		}
		x, _ := m.findPool(name)
		lost, list := lostMembers(x), data[client.Storage](m, "storage").Disks
		switch {
		case len(lost) == 0:
			return m.para(m.t("pool.replace_not_needed"))
		case len(list) == 0:
			return m.para(m.t("pool.replace_need_disk"))
		case len(list) == 1:
			pick = list[0].ID
		}
		rows := append(m.para(m.t("tui.replace_text", "disk", m.memberName(x, lost[0]))), row{})
		var disk *client.Candidate
		for i, c := range list {
			box := "( ) "
			if c.ID == pick {
				box, disk = "(*) ", &list[i]
			}
			rows = append(rows, row{id: c.ID, text: box + m.cols(9, shortDev(c.Device), 9, m.bytes(c.Size), 17, c.Model, m.serialEnd(c.ID)),
				toggle: func() tea.Cmd {
					if pick != c.ID {
						wipe(f, "disks")
					}
					pick = c.ID
					return nil
				}})
			rows = append(rows, m.sickRow(c)...)
		}
		rows = append(rows, row{})
		if disk == nil {
			return append(rows, row{text: m.t("pool.pick_one"), dim: true})
		}
		dev := shortDev(disk.Device)
		rows = append(rows, m.para(m.t("pool.replace_erase"))...)
		rows = append(rows, row{text: "  " + m.cut(dev+": "+m.contents(*disk), bodyW-2), dim: true})
		rows = append(append(rows, m.sickPick(*disk)...), row{})
		rows = append(rows, m.para(m.t("tui.type_disk", "name", dev))...)
		rows = append(rows, m.formRows(f)...)
		return append(rows, row{}, button("go", m.t("pool.replace_named"), "tui.k.run", func() tea.Cmd {
			if cmd, wrong := m.eraseMistake(p, []string{dev}); wrong {
				return cmd
			}
			body := map[string]any{"disk": pick, "admin_password": f.Get("password").In.Value()}
			send := func() tea.Cmd {
				return m.changeOr("POST", "/storage/pools/"+url.PathEscape(name)+"/replace", body, nil, func() tea.Cmd {
					m.close(p)
					m.say(m.t("pool.replace_started"), false)
					return nil
				}, m.badPassword(p))
			}
			if cmd, asked := m.askCopies([]client.Candidate{*disk}, func() tea.Cmd { body["erase_copies"] = true; return send() }); asked {
				return cmd
			}
			return send()
		}))
	}
	return p
}
