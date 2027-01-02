// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/fake"
)

const wired = "5b1c3c1e-8f3e-4c39-9c8d-1f2a3b4c5d6e"

func addressForm(a *app) {
	a.open(secNetwork)
	a.press1("net:" + wired)
	a.press1("address")
	a.choose("method")
	a.keys("space")
	a.typed("address", "192.168.1.30")
}

func setChange(a *app, state string, ready bool) { setChecks(a, state, ready, "ok", "ok") }

func setChecks(a *app, state string, ready bool, router, names string) {
	checks := []any{map[string]any{"what": "router", "address": "192.168.1.1", "state": router}}
	if names != "" {
		checks = append(checks, map[string]any{"what": "names", "state": names})
	}
	a.api.Edit("network", func(d map[string]any) {
		d["address_change"] = map[string]any{"uuid": wired, "device": "enp1s0", "state": state, "method": "manual",
			"address": "192.168.1.30", "previous": "192.168.1.20", "ready": ready, "expires_in": 45, "checks": checks}
	})
}

func addressWaits(a *app, state string, ready bool) {
	setChange(a, state, ready)
	a.open(secNetwork)
	a.keys("f5")
	a.run(a.push(a.changePage()))
}

func TestChangeAddress(t *testing.T) {
	a := home(t, fake.New(t).Home())
	addressForm(a)
	a.has("Сеть / Адрес сервера", "[192.168.1.30", "[24", "60 секунд")
	const path = "/network/connections/" + wired + "/address"

	// A refused value takes the focus to its field.
	a.api.On("PUT "+path, func(fake.Request) *fake.Answer { return fake.Error(400, "gateway_invalid") })
	a.press1("next")
	a.has("Шлюз — это адрес роутера")
	if a.page().focus != "gateway" {
		t.Error("focus", a.page().focus)
	}

	a.api.On("PUT "+path, func(r fake.Request) *fake.Answer {
		if r.Body["confirm"] != nil {
			setChange(a, "applying", false)
		}
		return nil
	})
	a.press1("next")
	a.has("Попробовать новые настройки?", "Сервер перейдёт на адрес 192.168.1.30", "Копирование в общие папки", "> Отмена", "По SSH")
	a.press1("ok")
	a.has("Сеть / Новый адрес", "Сервер применяет", "Осталось 45 с")
	a.hasNot("Оставить новый адрес")
	setChange(a, "waiting", true)
	a.now = a.now.Add(2 * time.Second)
	a.o.Still = false
	a.run(a.onTick())
	a.has("Новый адрес: 192.168.1.30", "Осталось 45 с", "https://192.168.1.30", "● Роутер 192.168.1.1 отвечает", "● Сервер находит сайты", "> Оставить новый адрес")
	a.now = a.now.Add(time.Second)
	a.has("Осталось 44 с")
	setChange(a, "kept", false)
	a.press1("keep")
	a.has("Новый адрес сохранён", "https://kinolune.local")
	sent := a.api.Sent()
	if got := sent[len(sent)-1].String(); got != "POST /network/address-change/confirm null" {
		t.Error(got)
	}
	last := sent[len(sent)-2]
	if last.Body["confirm"] == nil {
		t.Error("no token")
	}
	delete(last.Body, "confirm")
	want := `PUT ` + path + ` {"ipv4":{"address":"192.168.1.30","dns":["192.168.1.1"],"gateway":"192.168.1.1","method":"manual","prefix":24},"ipv6":"auto"}`
	if got := last.String(); got != want {
		t.Errorf("%s\nwant %s", got, want)
	}
}

// Whoever logs in during the minute sees the question at once.
func TestAddressAfterLogin(t *testing.T) {
	a := start(t, fake.New(t).Home())
	setChange(a, "waiting", true)
	a.keys("="+fake.Password, "enter")
	a.has("Новый адрес: 192.168.1.30", "> Оставить новый адрес")
	a.open(secOverview)
	a.has("Новый адрес ждёт подтверждения")
	// Nobody confirmed: the page tells it.
	addressWaits(a, "returned", false)
	a.has("Вернулись прежние настройки", "192.168.1.20")
}

// The port has the address, but it is of no use: Enter must not save it.
func TestAddressWithoutInternet(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.o.Still = false
	look := func(router, names string) {
		setChecks(a, "waiting", true, router, names)
		a.now = a.now.Add(2 * time.Second)
		a.run(a.onTick())
	}
	setChecks(a, "waiting", true, "checking", "checking")
	a.open(secNetwork)
	a.keys("f5")
	a.run(a.push(a.changePage()))
	a.has("Спрашиваем роутер 192.168.1.1", "Проверяем DNS-серверы", "> Вернуть прежние", "Оставить новый адрес")
	look("silent", "silent")
	a.has("▲ Роутер 192.168.1.1 не отвечает", "▲ Сервер не находит сайты", "> Вернуть прежние", "Оставить новый адрес")
	look("ok", "silent")
	a.has("● Роутер", "▲ Сервер не находит", "> Вернуть прежние")
	look("ok", "ok") // it only took longer
	a.has("● Сервер находит сайты", "> Оставить новый адрес")

	a = home(t, fake.New(t).Home())
	setChecks(a, "waiting", true, "none", "")
	a.open(secNetwork)
	a.keys("f5")
	a.run(a.push(a.changePage()))
	a.has("▲ В этих настройках нет роутера", "> Вернуть прежние")
	setChange(a, "kept", false)
	a.press1("keep") // a network without internet is a network too
	a.has("Новый адрес сохранён")
}

func editWired(a *app, f func(map[string]any)) {
	a.api.Edit("connections", func(d map[string]any) {
		for _, x := range d["connections"].([]any) {
			if c := x.(map[string]any); c["uuid"] == wired {
				f(c)
			}
		}
	})
}

// What the form does not change is told.
func TestAddressStays(t *testing.T) {
	a := home(t, fake.New(t).Home())
	editWired(a, func(c map[string]any) {
		c["ipv4"] = map[string]any{"method": "auto", "dns": []any{"9.9.9.9"}, "extra": []any{"192.168.1.20/24"}}
	})
	a.open(secNetwork)
	a.keys("f5")
	a.press1("net:" + wired)
	a.press1("address")
	a.has("Другие адреса этой сети останутся: 192.168.1.20/24", "При DHCP у сети останутся свои DNS-серверы: 9.9.9.9")
	// The fixed one is not offered as the one the router gave.
	a.choose("method")
	a.keys("space")
	a.hasNot("[192.168.1.20")
}

func TestAddressOfPort(t *testing.T) {
	a := home(t, fake.New(t).Home())
	editWired(a, func(c map[string]any) { c["address_editable"], c["controller"] = false, "br0" })
	a.open(secNetwork)
	a.keys("f5")
	a.press1("net:" + wired)
	a.has("Порт входит в br0")
	a.hasNot("Изменить адрес")
}

func TestCommandLine(t *testing.T) {
	kiosk := func(o *Options) { o.Kiosk = true }
	// Before the log-in the key works at once.
	a := start(t, fake.New(t).Home(), kiosk)
	a.has("F3 командная строка")
	a.keys("f3")
	if !a.left || a.Code() != ExitShell {
		t.Error("left", a.left, "code", a.Code())
	}
	// In a session the way back is told first.
	a = home(t, fake.New(t).Home(), kiosk)
	a.keys("f3")
	a.has("Командная строка", "наберите menu", "exit")
	if a.left {
		t.Fatal("no question")
	}
	a.keys("enter")
	if !a.left || a.Code() != ExitShell {
		t.Error("left", a.left, "code", a.Code())
	}
	// Over SSH the shell is under the program: an ordinary end.
	a = home(t, fake.New(t).Home())
	a.keys("0", "enter")
	a.has("вы вернётесь в терминал", "наберите menu")
	a.hasNot("exit")
	a.keys("enter")
	if !a.left || !a.Done() || a.Code() != 0 {
		t.Error("left", a.left, "code", a.Code())
	}
}

// Nothing to manage: the server's own screen gives way to the log-in. Any
// other terminal keeps waiting.
func TestGivesUp(t *testing.T) {
	for _, kiosk := range []bool{true, false} {
		a := start(t, fake.New(t).Home(), func(o *Options) { o.Kiosk = kiosk })
		a.o.Still = false
		step := func(d time.Duration) {
			for end := a.now.Add(d); a.now.Before(end); {
				a.now = a.now.Add(time.Second)
				a.run(a.onTick())
			}
		}
		a.api.Down(true)
		step(lookEvery) // noticed without a key
		if !a.down {
			t.Fatal("the log-in screen does not see that the server is gone")
		}
		step(80 * time.Second)
		a.api.Down(false)
		step(6 * time.Second)
		if a.down || a.left {
			t.Fatal("did not come back")
		}
		a.api.Down(true)
		a.run(a.reach())
		step(89 * time.Second) // counted from the new failure
		if a.left {
			t.Fatal("too early")
		}
		step(2 * time.Second)
		if a.left != kiosk || kiosk && a.Code() != ExitDown {
			t.Error("kiosk", kiosk, "left", a.left, "code", a.Code())
		}
	}
	a := start(t, fake.New(t).Home(), func(o *Options) { o.Kiosk = true })
	a.api.Down(true)
	a.run(a.reach())
	a.has("F3 командная строка")
	a.keys("f3")
	if !a.left || a.Code() != ExitShell {
		t.Error("no way out while the server does not answer")
	}
}

func TestTextSize(t *testing.T) {
	n := 0
	a := start(t, fake.New(t).Home(), func(o *Options) { o.Kiosk, o.TextSize = true, func() bool { n++; return true } })
	a.keys("f9") // before the log-in too
	a.keys("f1")
	a.has("F9")
	if n != 1 {
		t.Error(n)
	}
	b := start(t, fake.New(t).Home(), func(o *Options) { o.Kiosk = true })
	b.keys("f9", "f1")
	b.hasNot("F9")
}

// BUG-964: the kernel has dropped the font, it is set again, and the screen is drawn anew.
func TestLostFont(t *testing.T) {
	lost := false
	a := start(t, fake.New(t).Home(), func(o *Options) { o.Kiosk, o.KeepFont = true, func() bool { return lost } })
	drawn := func() bool {
		batch, _ := a.send(tickMsg{})().(tea.BatchMsg)
		for _, c := range batch {
			if c != nil && c() == tea.ClearScreen() {
				return true
			}
		}
		return false
	}
	lost = true
	if !drawn() {
		t.Error("the letters that were lost stay black squares")
	}
}

// BUG-963: the screen speaks the language of the server and takes another one when it is changed in
// the web control; what a person took with F2 stays until then.
func TestLanguageOfTheServer(t *testing.T) {
	api := fake.New(t).Home()
	say := func(lang string) { api.Edit("info", func(d map[string]any) { d["language"] = lang }) }
	say("uk")
	a := start(t, api, func(o *Options) { o.Kiosk, o.Follow, o.Lang = true, true, "en" })
	a.has("Керування сервером")
	a.keys("f2")
	a.hasNot("Керування сервером")
	a.run(a.reach())
	a.hasNot("Керування сервером")
	say("ru")
	a.run(a.reach())
	a.has("Управление сервером")
	say("")
	a.run(a.reach())
	a.has("Управление сервером")
	// A terminal with a language of its own keeps it.
	start(t, api, func(o *Options) { o.Lang = "en" }).has("Server management")
}
