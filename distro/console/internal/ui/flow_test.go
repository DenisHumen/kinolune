// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"strings"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/fake"
	"github.com/DenisHumen/kinolune/distro/console/kit/kittest"
)

func TestLogin(t *testing.T) {
	a := start(t, fake.New(t).Home())
	a.keys("enter")
	a.has("Введите имя и пароль.")
	a.keys("=wrong", "enter")
	a.has("Неверное имя или пароль.")
	a.api.On("POST /session", func(fake.Request) *fake.Answer {
		x := fake.Error(429, "locked")
		x.Header = map[string]string{"Retry-After": "30"}
		return x
	})
	a.keys("="+fake.Password, "enter")
	a.has("Слишком много попыток входа. Повторите через 30 с.")
	a.api.On("POST /session", nil)
	a.keys("=" + fake.Password)
	if strings.Contains(a.View(), fake.Password) {
		t.Error("the password is on the screen")
	}
	a.keys("enter")
	a.has("Обзор", "Требует внимания")
	if a.api.Sessions() != 1 {
		t.Error("sessions", a.api.Sessions())
	}
	a.keys("ctrl+c")
	a.has("Выйти из управления?")
	a.keys("enter") // Отмена
	if a.left || a.quit != nil {
		t.Error("cancel left the program")
	}
	a.keys("ctrl+c", "down", "enter")
	if !a.left || !a.Done() {
		t.Error("the program did not end")
	}
}

func TestKioskReturnsToLogin(t *testing.T) {
	a := home(t, fake.New(t).Home(), func(o *Options) { o.Kiosk = true })
	a.keys("ctrl+c", "down", "enter")
	if a.left || a.login == nil || a.api.Sessions() != 0 {
		t.Errorf("left %v, login %v, sessions %d", a.left, a.login != nil, a.api.Sessions())
	}
	a.keys("ctrl+c")
	if a.left {
		t.Error("the server's own screen must not end")
	}
}

// An ended session returns to the log-in; the refused change is not repeated.
func TestSessionEnds(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secShares)
	a.api.Logout()
	a.press1("guest")
	a.has("Сеанс завершён. Войдите снова.")
	a.keys("="+fake.Password, "enter")
	a.sent()
}

func TestIdle(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.o.Still = false
	a.now = a.now.Add(idleLimit - time.Second)
	a.run(a.onTick())
	if a.login != nil {
		t.Fatal("too early")
	}
	a.now = a.now.Add(time.Second)
	a.run(a.onTick())
	if a.login == nil || a.login.locked || a.api.Sessions() != 0 {
		t.Error("the session goes on")
	}
}

func TestDown(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secStorage)
	a.press1("create")
	a.keys("space")
	a.api.Down(true)
	a.keys("f5")
	a.has("Управление сервером не отвечает", "Последняя попытка: 12:00:00")
	a.keys("enter")
	a.has("Управление сервером не отвечает")
	a.api.Down(false)
	a.now = a.now.Add(retryEvery)
	a.o.Still = false
	a.run(a.onTick())
	a.has("Новое хранилище", "[x] sdc") // what was chosen stays
}

func wizardTo3(t *testing.T) *app {
	a := home(t, fake.New(t).Home())
	a.open(secStorage)
	a.press1("create")
	a.has("1 из 3", "[ ] sdc", "есть данные")
	a.hasNot("nvme0n1", "sdb")
	a.press1("next")
	a.has("Выберите диски")
	a.choose("WDC-WD-C5678")
	a.keys("space")
	a.choose("WDC-WD-D9012")
	a.keys("space")
	a.api.On("POST /storage/plan", func(r fake.Request) *fake.Answer {
		if r.Body["goal"] == "safe" {
			return fake.Error(400, "bad_request")
		}
		return nil
	})
	a.press1("next")
	a.has("2 из 3", "(*) ", "нужно 3 диска", "4,0 ТБ")
	a.choose("safe")
	a.keys("space")
	a.press1("next")
	a.has("2 из 3") // refused
	a.choose("mirror")
	a.keys("space")
	a.press1("next")
	a.has("3 из 3", "btrfs «archive»", "диск пуст", "sdc sdd")
	return a
}

func TestCreatePool(t *testing.T) {
	a := wizardTo3(t)
	a.press1("go")
	a.typed("name", "Архив")
	a.press1("go")
	a.typed("name", "media")
	a.press1("go")
	a.has("media")
	a.typed("name", "archive")
	a.typed("disks", "sdc")
	a.typed("password", fake.Password)
	a.press1("go")
	a.has("Введите имена точно: sdc sdd")
	a.sent() // nothing until everything is right

	a.typed("disks", "/dev/sdd, sdc")
	a.choose("go")
	if strings.Contains(a.View(), fake.Password) {
		t.Error("the password is on the screen")
	}
	cmd := a.send(kittest.Key(t, "enter"))
	a.has("Выполняется", "Создаю хранилище archive", "0:00")
	a.hasNot("%")
	a.now = a.now.Add(75 * time.Second)
	a.has("1:15")
	a.api.Edit("storage", func(d map[string]any) {
		d["pools"] = append(d["pools"].([]any), map[string]any{"name": "archive", "layout": "btrfs raid1/raid1", "mounted": true, "size": 4e12, "free": 4e12})
	})
	a.run(cmd)
	a.has("Хранилище / archive", "Хранилище archive")
	a.sent(`POST /storage/pools {"admin_password":"correct horse","disks":["WDC-WD-C5678","WDC-WD-D9012"],"goal":"mirror","name":"archive"}`)
}

func TestCreatePoolRefused(t *testing.T) {
	a := wizardTo3(t)
	a.api.On("POST /storage/pools", func(fake.Request) *fake.Answer { return fake.Error(403, "wrong_admin_password") })
	a.typed("name", "archive")
	a.typed("disks", "sdc sdd")
	a.typed("password", "nope")
	a.press1("go")
	a.has("3 из 3", "Неверный пароль администратора.", "[archive")
	if p := a.page(); p.focus != "password" || p.form.Value("password") != "" {
		t.Errorf("focus %q", p.focus)
	}
}

// A pool being created keeps the session locked, not closed.
func TestLockWhileWorking(t *testing.T) {
	a := wizardTo3(t)
	a.typed("name", "archive")
	a.typed("disks", "sdc sdd")
	a.typed("password", fake.Password)
	a.choose("go")
	cmd := a.send(kittest.Key(t, "enter"))
	a.now = a.now.Add(idleLimit)
	a.o.Still = false
	a.run(a.onTick())
	a.has("Экран заблокирован")
	if a.api.Sessions() != 1 {
		t.Error("the session was closed under a running operation")
	}
	a.keys("="+fake.Password, "enter")
	a.o.Still = true
	a.has("Создаю хранилище archive")
	a.run(cmd)
	a.has("Хранилище archive")
}

func TestReplaceDisk(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.keys("enter", "enter") // the first problem of the overview
	a.open(secStorage)
	a.press1("pool:media")
	a.has("не хватает диска", "Отсутствует", "2,8 из 4,0 ТБ (70 %)")
	a.press1("replace")
	a.has("ID 2", "Выберите")
	a.choose("WDC-WD-D9012")
	a.keys("space")
	a.typed("disks", "sde")
	a.typed("password", fake.Password)
	a.press1("go")
	a.has("Введите имена точно: sdd")
	a.typed("disks", "sdd")
	a.press1("go")
	a.has("Хранилище / media")
	a.sent(`POST /storage/pools/media/replace {"admin_password":"correct horse","disk":"WDC-WD-D9012"}`)
}

func TestMountAndUnmount(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secStorage)
	a.press1("disk:WDC-WD-C5678")
	a.has("5400", "36 000 ч", "archive")
	a.press1("block:sdc1")
	a.keys("esc")
	a.press1("disk:SanDisk-U1XXXX")
	a.press1("block:sdf1")
	a.sent(`POST /disks/sdc1/mount null`)
	a.keys("enter") // Отмена
	a.sent(`POST /disks/sdc1/mount null`)
	a.press1("block:sdf1")
	a.press1("ok")
	a.sent(`POST /disks/sdc1/mount null`, `POST /disks/sdf1/unmount null`)
	a.has("Хранилище / sdf")
}

func TestUpdateApply(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secUpdates)
	a.has("Есть обновление", "Быстрее сканирование", "734 МБ")
	a.press1("apply")
	a.has("Установить обновление 45.20261218.1?", "Медиасервер: идёт воспроизведение", "вернётся к 45.20261201.1")
	if a.page().focus != "cancel" {
		t.Error("focus", a.page().focus)
	}
	a.keys("enter")
	a.sent(`POST /system/update/apply {"when":"now"}`)
	a.press1("apply")
	a.api.ForgetTokens() // the page stood open too long
	a.press1("ok")
	a.has("Установить обновление 45.20261218.1?", "Подтверждение устарело")
	a.press1("ok")
	a.has("Устанавливаю обновление и перезагружаюсь…")
	a.sent(`POST /system/update/apply {"when":"now"}`, `POST /system/update/apply {"when":"now"}`,
		`POST /system/update/apply {"confirm":"t3","when":"now"}`, `POST /system/update/apply {"when":"now"}`,
		`POST /system/update/apply {"confirm":"t4","when":"now"}`)
}

func TestUpdateOther(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secUpdates)
	a.press1("download")
	a.press1("window")
	a.has("Обновление установится в окне обслуживания.")
	a.press1("rollback")
	a.has("Откатить к 45.20261120.1?")
	a.press1("ok")
	a.sent(`POST /system/update/download null`, `POST /system/update/apply {"when":"maintenance"}`,
		`POST /system/update/rollback {"reboot":true}`, `POST /system/update/rollback {"confirm":"t2","reboot":true}`)
	a.api.Edit("update", func(d map[string]any) {
		d["update"].(map[string]any)["operation"] = map[string]any{"kind": "download", "started_at": "2026-12-20T11:58:30Z"}
	})
	a.keys("f5")
	a.has("Скачивание", "1:30")
	for _, r := range a.page().rows() {
		if r.id != "" && r.id != "settings" {
			t.Error("offered while the agent works:", r.id)
		}
	}
}

func TestUpdateSettings(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secUpdates)
	a.press1("settings")
	a.typed("window", "night")
	a.press1("save")
	a.has("Укажите в виде 03:00-05:00.")
	a.typed("window", "01:00-02:00")
	a.choose("channel")
	a.keys("space")
	a.press1("save")
	a.has("Сменить канал обновлений?")
	a.sent()
	a.press1("ok")
	a.has("Сохранено")
	a.sent(`PUT /system/update/settings {"channel":"beta","window":"01:00-02:00"}`)
	if len(a.stacks[secUpdates]) != 1 {
		t.Error("the settings are still open")
	}
}

func TestPower(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secPower)
	a.press1("poweroff")
	a.has("Выключить сервер?", "Медиасервер: идёт воспроизведение")
	a.press1("ok")
	a.sent(`POST /power/poweroff {}`, `POST /power/poweroff {"confirm":"t2"}`)
	a.has("Выключаюсь…")
	a.open(secPower)
	a.press1("logout")
	if a.login == nil || a.api.Sessions() != 0 {
		t.Error("still logged in")
	}
}

func TestShares(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secShares)
	a.has(`\\kinolune\Media`, "smb://kinolune.local/Media")
	a.choose("guest")
	a.keys("space")
	a.sent(`PUT /sharing {"media_guest_read":true}`)
}

func TestNetwork(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secNetwork)
	a.has("Интернет есть", "192.168.1.20/24", "HomeWiFi")
	a.choose("fw:cockpit")
	a.keys("space")
	a.choose("wifi")
	a.keys("space")
	a.has("Выключить Wi-Fi?")
	a.press1("ok")
	a.press1("net:a7d2e0f4-2b6c-4e8a-9f1d-0c3b5a7e9d21")
	a.press1("up")
	a.keys("esc")
	a.press1("net:5b1c3c1e-8f3e-4c39-9c8d-1f2a3b4c5d6e")
	a.press1("down")
	a.has("связь с ним пропадёт")
	a.press1("ok")
	a.sent(`PUT /firewall/openings/cockpit {"open":true}`, `PUT /network/wireless {"enabled":false}`,
		`POST /network/connections/a7d2e0f4-2b6c-4e8a-9f1d-0c3b5a7e9d21/up null`,
		`POST /network/connections/5b1c3c1e-8f3e-4c39-9c8d-1f2a3b4c5d6e/down null`)
}

func TestSSH(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secNetwork)
	a.choose("ssh")
	a.keys("space")
	a.press1("ok")
	a.sent(`PUT /ssh {"enabled":true}`)
	a.api.Edit("ssh", func(d map[string]any) { d["authorized_keys"] = 0 })
	a.keys("f5")
	a.choose("ssh")
	a.keys("space")
	a.has("нет ни одного SSH-ключа")
	a.keys("enter")
	a.sent(`PUT /ssh {"enabled":true}`)
}

func TestUsers(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secUsers)
	a.press1("user:anna")
	for _, r := range a.page().rows() {
		if r.id == "delete" || r.id == "admin" {
			t.Error("offered for the own account:", r.id)
		}
	}
	a.keys("esc")
	a.press1("add")
	a.typed("login", "Vera")
	a.press1("go")
	a.has("латинские строчные")
	a.typed("login", "vera")
	a.typed("new", "tape measure")
	a.typed("again", "tape")
	a.press1("go")
	a.has("Пароли не совпадают.")
	a.typed("again", "tape measure")
	a.press1("go")
	a.has("Введите свой пароль.")
	a.typed("password", fake.Password)
	a.api.On("POST /users", func(fake.Request) *fake.Answer { return fake.Error(409, "conflict") })
	a.press1("go")
	a.has("Пользователь с таким именем уже есть.")
	a.api.On("POST /users", nil)
	a.press1("go")
	a.has("Пользователь vera создан")
	a.press1("user:boris")
	a.press1("admin")
	a.typed("password", fake.Password)
	a.press1("go")
	a.press1("delete")
	a.typed("name", "anna")
	a.typed("password", fake.Password)
	a.press1("go")
	a.typed("name", "boris")
	a.press1("go")
	a.has("Пользователь boris удалён", "Добавить пользователя")
	sent := a.api.Sent()
	if len(sent) != 4 {
		t.Fatal(sent)
	}
	a.sent(sent[0].String(), `POST /users {"admin":false,"admin_password":"correct horse","full_name":"","password":"tape measure","username":"vera"}`,
		`PUT /users/boris/admin {"admin":true,"admin_password":"correct horse"}`, `DELETE /users/boris {"admin_password":"correct horse"}`)
}

func TestServices(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secServices)
	a.press1("smb.service")
	a.has("Не работает")
	a.press1("restart")
	a.sent(`POST /services/smb.service/restart null`)
	a.keys("esc")
	a.press1("alpha-admin.service")
	a.press1("restart")
	a.has("закроют все сеансы")
	a.sent(`POST /services/smb.service/restart null`)
	a.press1("ok")
	a.sent(`POST /services/smb.service/restart null`, `POST /services/alpha-admin.service/restart null`)
}

func TestJournal(t *testing.T) {
	api := fake.New(t).Home()
	api.Edit("journal", func(d map[string]any) {
		e := d["entries"].([]any)
		e[4].(map[string]any)["message"] = "Transcoder exited\x1b[2J with code 1, retrying"
	})
	a := home(t, api)
	a.open(secJournal)
	a.press1("alpha-media.service")
	a.has("Журнал / Медиасервер", "6 строк, следим", "Сегодня", "Playback started")
	if strings.Contains(a.View(), "\x1b[2J") {
		t.Error("a control sequence reached the terminal")
	}
	a.keys("=у") // the E key of a Cyrillic layout
	a.has("1 строка, только ошибки", "Transcoder exited")
	a.hasNot("Playback started")
	a.keys("e", "/")
	a.typed("text", "scan")
	a.keys("enter")
	a.has("2 строки", "Library scan finished")
	a.hasNot("Playback started")
	a.keys("enter")
	a.has("Запись", "Library scan finished in 9 min")
	a.keys("esc", "f", "f")
	a.hasNot("следим")
	a.sent()
}

func TestNotice(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.keys("enter")
	a.press1("nid-space_low")
	a.has("/srv/media почти заполнена", "Занято 87 %")
	a.press1("hide")
	a.has("Обзор")
	a.sent(`POST /notices/id-space_low/read null`)
}

func TestHealthy(t *testing.T) {
	a := home(t, fake.New(t).Healthy())
	a.keys("enter")
	a.has("● В порядке")
	a.hasNot("Требует внимания")
	// Not «В порядке» while one of the answers is missing.
	api := fake.New(t).Healthy()
	api.On("GET /disks", func(fake.Request) *fake.Answer { return fake.Error(502, "system") })
	a = home(t, api)
	a.has("Состояние неизвестно")
	a.hasNot("● В порядке")
}

func TestErrorsStay(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.open(secShares)
	a.api.On("PUT /sharing", func(fake.Request) *fake.Answer { return fake.Error(500, "something_new") })
	a.press1("guest")
	a.has("Системная ошибка. Код: something_new.")
	if n := len(a.api.Sent()); n != 1 {
		t.Error("sent", n, "times")
	}
}

// The key held on the screen before must not agree to anything; a click only
// selects.
func TestConfirmGuard(t *testing.T) {
	a := home(t, fake.New(t).Home(), func(o *Options) {})
	a.open(secPower)
	a.press1("reboot")
	a.o.Still = false
	a.View()
	click := func(id string) {
		for _, h := range a.hits {
			if h.id == id {
				a.run(a.send(tea.MouseMsg{X: h.x0 + 3, Y: h.y, Action: tea.MouseActionPress, Button: tea.MouseButtonLeft}))
				a.View()
				return
			}
		}
		t.Fatal("no ", id)
	}
	click("ok")
	click("ok")
	a.sent(`POST /power/reboot {}`)
	if a.page().focus != "ok" {
		t.Error("the click did not select")
	}
	a.keys("enter")
	a.sent(`POST /power/reboot {}`)
	a.now = a.now.Add(heldKey)
	a.keys("enter")
	a.sent(`POST /power/reboot {}`, `POST /power/reboot {"confirm":"t2"}`)
}

func TestMouse(t *testing.T) {
	a := home(t, fake.New(t).Home())
	at := func(section int, id string) {
		t.Helper()
		a.View()
		for _, h := range a.hits {
			if h.section == section && h.id == id {
				a.run(a.send(tea.MouseMsg{X: h.x0 + 1, Y: h.y, Action: tea.MouseActionPress, Button: tea.MouseButtonLeft}))
				return
			}
		}
		t.Fatal("no ", section, id)
	}
	at(secStorage, "")
	at(-1, "pool:media")
	a.has("Хранилище")
	at(-1, "pool:media")
	a.has("Хранилище / media")
}

// Everything that erases, reboots or cuts off is behind a page of its own
// that starts with «Отмена», or behind a form with the password.
func TestNothingDangerousAtOnce(t *testing.T) {
	for sec := range numSections {
		a := home(t, fake.New(t).Home())
		a.open(sec)
		var walk func(depth int)
		walk = func(depth int) {
			for _, r := range a.page().rows() {
				if r.act == nil && r.toggle == nil {
					continue
				}
				before, depthBefore := len(a.api.Sent()), len(a.stacks[a.sec])
				if a.login != nil {
					return
				}
				a.press1(r.id)
				for _, s := range a.api.Sent()[before:] {
					for _, x := range []string{"DELETE /users", "/down null", "/unmount", "PUT /ssh", "/storage/pools", "alpha-admin.service/restart", "confirm"} {
						if strings.Contains(s.String(), x) {
							t.Errorf("section %d, row %s: one key sent %s", sec, r.id, s)
						}
					}
				}
				if a.login != nil || a.sec != sec {
					return
				}
				if p := a.page(); len(a.stacks[a.sec]) > depthBefore {
					if p.confirm && p.focus != "" && p.focus != "cancel" {
						t.Errorf("%s: the focus is on %q", r.id, p.focus)
					}
					if depth < 2 && !p.confirm && p.form == nil {
						walk(depth + 1)
					}
				}
				for len(a.stacks[a.sec]) > depthBefore {
					a.pop()
				}
			}
		}
		walk(0)
	}
}

func TestSameNames(t *testing.T) {
	for in, want := range map[string]bool{"sdc sdd": true, "sdd,sdc": true, "/dev/sdc /dev/sdd": true, "sdc": false, "sdc sdd sde": false, "": false, "sdc sdc": false} {
		if got := sameNames(in, []string{"sdc", "sdd"}); got != want {
			t.Error(in, got)
		}
	}
	if sameNames("", nil) {
		t.Error("nothing is not a name")
	}
}
