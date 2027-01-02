// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"fmt"
	"strings"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/internal/fake"
	"github.com/DenisHumen/kinolune/distro/console/kit/kittest"
)

// What a terminal without UTF-8 gets: nothing above 0x7E, whatever the names
// and the log lines are. Some bytes of Cyrillic letters are C1 controls there.
func TestASCIIBytes(t *testing.T) {
	const evil = "nas\u045b2J\u045d0;x\u045c Архив"
	for _, s := range screens {
		api := fake.New(t).Home()
		api.Edit("info", func(d map[string]any) { d["hostname"] = evil })
		api.Edit("journal", func(d map[string]any) {
			for _, e := range d["entries"].([]any) {
				e.(map[string]any)["message"] = evil
			}
		})
		api.Edit("disks", func(d map[string]any) {
			for _, x := range d["drives"].([]any) {
				x.(map[string]any)["model"] = evil
				for _, b := range x.(map[string]any)["blocks"].([]any) {
					b.(map[string]any)["label"] = evil
				}
			}
		})
		a := home(t, api, func(o *Options) { o.ASCII = true })
		s.go_(a)
		a.keys("=Имя")
		v := a.View()
		if !strings.Contains(v, "nas?2J?0;x?") {
			t.Errorf("%s: no name of the server:\n%s", s.name, v)
		}
		for i, b := range []byte(v) {
			if b >= 0x7f {
				t.Errorf("%s: byte %#x at %d of\n%q", s.name, b, i, v)
				break
			}
		}
	}
}

// busyPool is a pool being created on a screen that has locked itself: the
// command is the request.
func busyPool(t *testing.T, set ...func(*Options)) (*app, tea.Cmd) {
	t.Helper()
	a := home(t, fake.New(t).Home(), set...)
	wizard3(a)
	a.typed("name", "archive")
	a.typed("disks", "sdc sdd")
	a.typed("password", fake.Password)
	a.choose("go")
	cmd := a.send(kittest.Key(t, "enter"))
	a.now = a.now.Add(idleLimit)
	a.o.Still = false
	a.run(a.onTick())
	a.has("Экран заблокирован")
	return a, cmd
}

// A locked session ends together with the work it was kept for.
func TestLockedSessionEnds(t *testing.T) {
	for _, kiosk := range []bool{false, true} {
		a, cmd := busyPool(t, func(o *Options) { o.Kiosk = kiosk })
		a.run(cmd)
		if a.api.Sessions() != 0 || a.login == nil || a.login.locked {
			t.Fatalf("sessions %d, login %+v", a.api.Sessions(), a.login)
		}
		a.has("Сеанс завершён")
		a.hasNot("archive") // the screen may stand where anybody sees it
		a.keys("="+fake.Password, "enter")
		a.has("Хранилище archive")
	}
}

// While the password is being checked the session stays: the answer decides.
func TestLockedLoginInFlight(t *testing.T) {
	a, cmd := busyPool(t)
	a.keys("=" + fake.Password)
	in := a.send(kittest.Key(t, "enter"))
	a.run(cmd)
	if a.login == nil || !a.login.locked {
		t.Fatal("the log-in was taken away")
	}
	a.run(in)
	if a.login != nil || a.api.Sessions() != 1 {
		t.Errorf("login %v, sessions %d", a.login != nil, a.api.Sessions())
	}
	a.has("Хранилище archive")
}

func TestQuitWhileLocked(t *testing.T) {
	a, _ := busyPool(t)
	a.keys("ctrl+c")
	v := a.View()
	for _, s := range []string{"Выйти из управления?", "> Отмена"} {
		if !strings.Contains(v, s) {
			t.Errorf("no %q on\n%s", s, v)
		}
	}
	for _, s := range []string{"Службы", "■", "▲", "Пароль"} {
		if strings.Contains(v, s) {
			t.Errorf("%q on\n%s", s, v)
		}
	}
	a.now = a.now.Add(heldKey)
	a.keys("enter")
	a.has("Экран заблокирован")
	a.keys("ctrl+c")
	a.now = a.now.Add(heldKey)
	a.keys("down", "enter")
	if !a.left || !a.Done() {
		t.Error("the program did not end")
	}

	a, _ = busyPool(t, func(o *Options) { o.Kiosk = true })
	a.keys("ctrl+c")
	a.has("Экран заблокирован")
	if a.quit != nil || a.left {
		t.Error("the server's own screen asks about leaving before the log-in")
	}
	a.keys("="+fake.Password, "enter")
	a.has("Создание хранилища archive")
}

// The server's own screen does not tell the last administrator's name.
func TestKioskForgetsName(t *testing.T) {
	for _, how := range []string{"leave", "idle"} {
		a := start(t, fake.New(t).Home(), func(o *Options) { o.Kiosk, o.User = true, "" })
		a.keys("="+fake.User, "down", "="+fake.Password, "enter")
		if a.login != nil {
			t.Fatal(a.View())
		}
		if how == "leave" {
			a.keys("ctrl+c", "down", "enter")
		} else {
			a.now, a.o.Still = a.now.Add(idleLimit), false
			a.run(a.onTick())
		}
		if a.login == nil || strings.Contains(a.View(), fake.User) {
			t.Errorf("%s:\n%s", how, a.View())
		}
		if rows, at := a.chosen(a.page()); rows[at].id != "user" {
			t.Errorf("%s: the focus is on %s", how, rows[at].id)
		}
	}
	a := home(t, fake.New(t).Home()) // over SSH the name stays
	a.run(a.leave(""))
	a.has("[" + fake.User)
}

// An expired confirmation asks again, with the work of that moment.
func TestExpiredConfirmation(t *testing.T) {
	api := fake.New(t).Home()
	api.Edit("power", func(d map[string]any) { d["inhibitors"] = []any{} })
	a := home(t, api)
	a.open(secPower)
	a.press1("reboot")
	a.hasNot("Медиасервер")
	api.ForgetTokens()
	api.Edit("power", func(d map[string]any) {
		d["inhibitors"] = []any{map[string]any{"who": "alpha-media", "why": "x", "mode": "block"}}
	})
	a.press1("ok")
	a.has("Перезагрузить сервер?", "Медиасервер: идёт воспроизведение", "Подтверждение устарело")
	if a.page().focus != "cancel" {
		t.Error("focus", a.page().focus)
	}
	a.sent(`POST /power/reboot {}`, `POST /power/reboot {"confirm":"t2"}`, `POST /power/reboot {}`)
	a.press1("ok")
	a.sent(`POST /power/reboot {}`, `POST /power/reboot {"confirm":"t2"}`, `POST /power/reboot {}`, `POST /power/reboot {"confirm":"t3"}`)
}

// Work on a pool is told in the person's words (BUG-397).
func TestPoolWorkBeforeRestart(t *testing.T) {
	api := fake.New(t).Home()
	api.Edit("power", func(d map[string]any) {
		d["inhibitors"] = []any{map[string]any{"who": "kinolune-storage", "why": "media: rebuilding", "mode": "delay"}}
	})
	a := home(t, api)
	a.open(secPower)
	a.press1("reboot")
	a.has("Хранилище «media»: данные копируются на диск.")
	a.hasNot("kinolune-storage")
}

// A pool that is changed says so by the name people gave it (DIST-046).
func TestPoolChange(t *testing.T) {
	api := fake.New(t).Home()
	set := func(change map[string]any) {
		api.Edit("storage", func(d map[string]any) {
			p := d["pools"].([]any)[0].(map[string]any)
			p["title"] = "Кино дома"
			h := p["health"].(map[string]any)
			h["state"], h["change"] = "changing", change
		})
	}
	set(map[string]any{"phase": "remove", "progress": 0.42})
	a := home(t, api)
	a.has("Кино дома", "меняется")
	a.open(secStorage)
	a.press1("pool:media")
	a.has("Кино дома", "Файлы переходят с диска", "42")
	set(map[string]any{"phase": "remove", "progress": 0.42, "error": "no_room"})
	a.keys("f5")
	a.has("не хватает места")
	a.hasNot("42 %")
}

// The question does not follow the person to another section.
func TestQuestionStaysBehind(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secPower)
	a.choose("reboot")
	cmd := a.send(kittest.Key(t, "enter"))
	a.open(secServices)
	a.run(cmd)
	a.has("Службы")
	a.hasNot("Перезагрузить сервер?")
	a.open(secPower)
	a.choose("reboot")
	cmd = a.send(kittest.Key(t, "enter"))
	a.keys("esc")
	a.run(cmd)
	if !a.inMenu {
		t.Error("the question took the focus from the menu")
	}
}

// see presses a key until the text is on the screen.
func (a *app) see(key, text string) {
	a.t.Helper()
	for range 60 {
		if strings.Contains(flat(a.View()), text) {
			return
		}
		a.keys(key)
	}
	a.t.Errorf("%s never shows %q:\n%s", key, text, a.View())
}

// Text above the first choice and below the last one can be read, however
// long it is.
func TestEverythingCanBeRead(t *testing.T) {
	api := fake.New(t).Home()
	api.Edit("storage", func(d map[string]any) {
		var l []any
		for i := range 8 {
			l = append(l, map[string]any{"id": fmt.Sprint("d", i), "device": fmt.Sprintf("/dev/sd%c", 'g'+i), "model": "WD40EFRX", "size": 4e12})
		}
		d["disks"] = l
	})
	a := home(t, api)
	a.open(secStorage)
	a.press1("create")
	for i := range 8 {
		a.choose(fmt.Sprint("d", i))
		a.keys("space")
	}
	a.press1("next")
	a.press1("next")
	a.has("3 из 3")
	a.choose("go")
	a.has("Всё, что сейчас есть на выбранных дисках, будет стёрто.", "Стереть диски")
	for _, key := range []string{"up", "pgup"} {
		a.choose("name")
		a.has("> Имя")
		a.see(key, "sdg ")
		a.see(key, "Новое хранилище 3 из 3 Всё, что сейчас")
		a.see("down", "> Имя")
	}
	// A key for a row out of sight brings the row back and does nothing else.
	a.choose("name")
	a.has("> Имя")
	a.see("pgup", "sdg ")
	a.hasNot("> Имя")
	a.keys("enter")
	a.has("> Имя")
	if a.page().focus != "name" {
		t.Error("the key worked on a row out of sight:", a.page().focus)
	}

	api = fake.New(t).Home()
	api.Edit("update", func(d map[string]any) {
		var s []string
		for i := range 120 {
			s = append(s, fmt.Sprintf("изменение%d", i))
		}
		d["update"].(map[string]any)["rollout"].(map[string]any)["notes"] = map[string]any{"ru": strings.Join(s, " ")}
	})
	a = home(t, api)
	a.open(secUpdates)
	a.see("up", "изменение60 ")
	a.see("up", "Есть обновление")
	a.see("down", "> Скачать")

	api = fake.New(t).Home()
	api.Edit("storage", func(d map[string]any) {
		h := d["pools"].([]any)[0].(map[string]any)["health"].(map[string]any)
		for i := range 7 {
			h["members"] = append(h["members"].([]any), map[string]any{"device": fmt.Sprintf("/dev/sd%c", 'k'+i), "devid": 10 + i, "state": "ok"})
		}
	})
	a = home(t, api)
	a.open(secStorage)
	a.press1("pool:media")
	a.see("home", "Требует внимания")
}

// fails makes a read answer with an error.
func fails(fake.Request) *fake.Answer { return fake.Error(500, "system") }

// The channel is behind, and a version that came back is offered: both are said.
func TestUpdatesSayWhatIsNotInstalled(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secUpdates)
	a.hasNot("старше вашей", "уже стояла")
	a.api.Edit("update", func(d map[string]any) {
		u := d["update"].(map[string]any)
		u["failed"], u["older"] = true, map[string]any{"version": "45.20261101.9", "digest": "sha256:old"}
	})
	a.keys("f5")
	a.has("На канале стоит версия старше вашей: 45.20261101.9.", "здесь уже стояла")
}

func TestStaleData(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secStorage)
	a.hasNot("обновить не удалось")
	a.api.On("GET /storage", fails)
	a.now = a.now.Add(3 * time.Hour)
	a.keys("f5")
	a.has("Данные на 12:00, обновить не удалось.", "media")
	if a.msg == "" {
		t.Error("F5 does not tell that it failed")
	}
	a.now = a.now.Add(24 * time.Hour)
	a.has("Данные на 20 дек, 12:00")
	a.api.On("GET /storage", nil)
	a.keys("f5")
	a.hasNot("обновить не удалось")

	// Not «В порядке» while the sources of the signs fail.
	a = home(t, fake.New(t).Healthy())
	a.has("● В порядке")
	a.api.On("GET /disks", fails)
	a.keys("f5")
	a.has("Состояние неизвестно", "обновить не удалось")
	a.hasNot("● В порядке")
}

// A timeout of a read does not warn about a repeated change.
func TestReadTimeout(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secUsers)
	s := a.source("users")
	s.val, s.err = nil, client.ErrTimeout
	a.has("Сервер не ответил вовремя. Повторите.", "Повторить")
	a.hasNot("Проверьте состояние")
}

// An answer from before a change does not hide the change.
func TestLateAnswer(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secShares)
	a.source("sharing").at = time.Time{}
	var late []tea.Msg
	var hold func(tea.Cmd)
	hold = func(c tea.Cmd) {
		if c == nil {
			return
		}
		switch msg := c().(type) {
		case nil:
		case tea.BatchMsg:
			for _, x := range msg {
				hold(x)
			}
		default:
			late = append(late, msg)
		}
	}
	hold(a.refresh(false))
	if len(late) == 0 {
		t.Fatal("nothing was asked")
	}
	a.api.Edit("sharing", func(d map[string]any) { d["media_guest_read"] = true })
	a.press1("guest")
	for _, msg := range late {
		a.run(a.send(msg))
	}
	a.has("Сохранено", "[x] Открывать без пароля")
}

func TestSmallWindow(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secShares)
	a.choose("guest")
	a.View()
	hits := append([]hit(nil), a.hits...)
	a.send(tea.WindowSizeMsg{Width: 70, Height: 20})
	a.keys("space", "enter", "f5")
	for _, h := range hits {
		a.run(a.send(tea.MouseMsg{X: h.x0 + 1, Y: h.y, Action: tea.MouseActionPress, Button: tea.MouseButtonLeft}))
	}
	a.sent()
	a.keys("f2")
	if !strings.Contains(a.View(), "80×24") || a.d.Lang == "ru" {
		t.Error(a.View())
	}
	a.keys("ctrl+c")
	if !a.left {
		t.Error("no way out of a small window")
	}
}

func longJournal(api *fake.Server, n int, text string) {
	api.Edit("journal", func(d map[string]any) {
		var l []any
		for i := range n {
			l = append(l, map[string]any{"time": fmt.Sprintf("2026-12-20T10:%02d:%02dZ", i/60, i%60), "priority": 6, "message": fmt.Sprint(text, i)})
		}
		d["entries"] = l
	})
}

func TestJournalMouse(t *testing.T) {
	api := fake.New(t).Home()
	longJournal(api, 60, "запись")
	open := func() *app {
		a := home(t, api)
		a.open(secJournal)
		a.press1("alpha-media.service")
		a.has("запись59", "обновляется")
		return a
	}
	a := open()
	for range 30 {
		a.run(a.send(tea.MouseMsg{Action: tea.MouseActionPress, Button: tea.MouseButtonWheelUp}))
		a.View()
	}
	a.hasNot("запись59", "обновляется")
	a = open()
	at := a.hits[3]
	for range 2 {
		a.run(a.send(tea.MouseMsg{X: at.x0 + 1, Y: at.y, Action: tea.MouseActionPress, Button: tea.MouseButtonLeft}))
		a.View()
	}
	a.has("Журнал / Запись")
}

// F5 asks for a log that is not followed, and the chosen line stays.
func TestJournalRefresh(t *testing.T) {
	api := fake.New(t).Home()
	longJournal(api, 5, "запись")
	a := home(t, api)
	a.open(secJournal)
	a.press1("alpha-media.service")
	a.keys("up")
	focus := a.page().focus
	longJournal(api, 6, "запись")
	a.now = a.now.Add(time.Hour)
	a.o.Still = false
	a.run(a.refresh(false))
	a.hasNot("запись5")
	a.keys("f5")
	a.has("запись5")
	if a.page().focus != focus {
		t.Error("the focus moved")
	}
}

func TestLongRecord(t *testing.T) {
	api := fake.New(t).Home()
	path := "/srv/" + strings.Repeat("abcdefghi/", 18) + "end"
	longJournal(api, 1, path)
	a := home(t, api)
	a.open(secJournal)
	a.press1("alpha-media.service")
	_, lines := a.Page()
	if !strings.Contains(lines[1].Text, path) {
		t.Errorf("the plain mode cuts the record: %q", lines[1].Text)
	}
	a.keys("enter")
	if v := strings.ReplaceAll(flat(a.View()), " ", ""); !strings.Contains(v, path+"0") {
		t.Error(a.View())
	}
}

func TestHelpAndDown(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.keys("f1")
	a.api.Down(true)
	a.run(a.refresh(true))
	a.has("не отвечает")
	a.help = true
	a.keys("esc")
	if a.help {
		t.Error("the help does not close")
	}
}

func TestSickDisks(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secStorage)
	a.press1("create")
	a.has("▲ Требует внимания")
	a.hasNot("Отмечен диск")
	a.choose("WDC-WD-C5678")
	a.keys("space")
	a.has("Отмечен диск, который изнашивается")
	a.choose("WDC-WD-D9012")
	a.keys("space")
	a.press1("next")
	a.press1("next")
	a.has("3 из 3", "▲ Требует внимания, btrfs")
	a.open(secStorage)
	a.press1("pool:media")
	a.press1("replace")
	a.has("▲ Требует внимания")
	a.choose("WDC-WD-D9012")
	a.keys("space")
	a.hasNot("Отмечен диск")
	a.choose("WDC-WD-C5678")
	a.keys("space")
	a.has("Отмечен диск, который изнашивается")
}

func TestNetworkMessages(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secNetwork)
	a.press1("net:a7d2e0f4-2b6c-4e8a-9f1d-0c3b5a7e9d21")
	a.press1("up")
	a.has("Подключение HomeWiFi…")
	a.keys("esc")
	a.press1("net:5b1c3c1e-8f3e-4c39-9c8d-1f2a3b4c5d6e")
	a.press1("down")
	a.press1("ok")
	a.has("отключено.")
	a.hasNot("Сохранено")
}

func TestErrorChangesLanguage(t *testing.T) {
	a := start(t, fake.New(t).Home())
	a.keys("=wrong", "enter")
	a.has("Неверное имя или пароль.")
	a.keys("f2")
	a.hasNot("Неверное")
	a.has(a.Text("err.invalid_credentials"))
}
