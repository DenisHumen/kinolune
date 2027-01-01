// SPDX-License-Identifier: MPL-2.0

package server

import (
	"cmp"
	"encoding/json"
	"fmt"
	"math/rand"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
)

// The films and shows of the demo: the wall of covers and the page of a film.
// The titles are made up and the covers are drawn here. What is deleted goes to
// the trash of demoLibrary and comes back from it.

type demoItem struct {
	id, kind, title, original, path, overview string
	year, season, episode, library, minutes   int
	added                                     time.Time
	poster, backdrop                          bool
	genres                                    []string
	score                                     float64
	beside                                    []string // files that lie next to it
	copies                                    []string // other files of the same film
	episodes                                  []*demoItem
	parent                                    string
}

type demoWall struct {
	lib   *demoLibrary
	items []*demoItem
	gone  map[string]*demoItem // id in the trash → what comes back with it
	found map[string]map[string]any
	next  int
}

func newDemoWall(lib *demoLibrary) *demoWall {
	w := &demoWall{lib: lib, gone: map[string]*demoItem{}, found: map[string]map[string]any{}, next: 1000}
	now := time.Now()
	day := func(n int) time.Time { return now.AddDate(0, 0, -n).Add(-time.Duration(n) * time.Minute) }
	film := func(x demoItem) *demoItem {
		w.next++
		x.id, x.kind = fmt.Sprintf("m%d", w.next), "movie"
		if x.library == 0 {
			x.library = 1
		}
		if x.minutes == 0 {
			x.minutes = 78 + w.next*7%64
		}
		if x.path == "" {
			x.path = fmt.Sprintf("%s (%d).mkv", x.title, x.year)
		}
		w.items = append(w.items, &x)
		return &x
	}
	film(demoItem{title: "Night Harbour", year: 2024, added: day(0), minutes: 105, poster: true, backdrop: true, genres: []string{"Драма", "Детектив"}, score: 7.4,
		overview: "Смотритель порта каждую ночь видит на воде один и тот же корабль. Утром его нет ни в одном журнале.",
		path:     "Night Harbour (2024).mkv", beside: []string{"Night Harbour (2024).ru.srt", "Night Harbour (2024).uk.srt", "Night Harbour (2024).en.srt"}})
	film(demoItem{title: "Третий этаж", original: "Third Floor", year: 2023, added: day(1), poster: true, backdrop: true, genres: []string{"Комедия"}, score: 6.8,
		overview: "Лифт в старом доме перестал останавливаться на третьем этаже. Соседи узнают, кто там живёт.",
		path:     "Третий этаж/Третий этаж (2023) 2160p.mkv", copies: []string{"Третий этаж/Третий этаж (2023) 1080p.mkv"}})
	film(demoItem{title: "Paper Lanterns", year: 2022, added: day(2), poster: true, overview: "A town lights a thousand lanterns to call the rain.", genres: []string{"Семейный"}})
	show := func(title string, year, library int, added time.Time, poster bool, overview string, seasons ...int) *demoItem {
		w.next++
		s := &demoItem{id: fmt.Sprintf("s%d", w.next), kind: "show", title: title, year: year, library: library, added: added, poster: poster, backdrop: poster, overview: overview, path: "Сериалы/" + title, genres: []string{"Приключения"}, score: 7.9}
		for n, many := range seasons {
			for e := 1; e <= many; e++ {
				w.next++
				x := &demoItem{id: fmt.Sprintf("e%d", w.next), kind: "episode", title: fmt.Sprintf("Серия %d", e), season: n + 1, episode: e, library: library, minutes: 41 + e%9, added: added, parent: s.id}
				if n == 0 && e <= 4 {
					x.title = []string{"Последний паром", "Свет не гаснет", "Письмо на льду", "Гости с материка, которых никто не ждал в это время года"}[e-1]
				}
				x.path = fmt.Sprintf("%s/Season %d/%s S%02dE%02d 1080p.mkv", s.path, n+1, title, n+1, e)
				s.episodes = append(s.episodes, x)
			}
		}
		w.items = append(w.items, s)
		return s
	}
	lights := show("Огни на краю", 2021, 1, day(3), true, "Шесть человек зимуют на острове, где маяк работает сам по себе.", 8, 6)
	w.next++
	lights.episodes = append([]*demoItem{{id: fmt.Sprintf("e%d", w.next), kind: "episode", title: "Как снимали остров", season: 0, episode: 1, library: 1, minutes: 24, parent: lights.id, path: lights.path + "/Specials/S00E01.mkv"}}, lights.episodes...)
	film(demoItem{title: "The Long Winter Road", year: 2025, added: day(4), poster: true, backdrop: true, overview: "Two brothers drive a library across the frozen sea."})
	film(demoItem{title: "Тиша над озером", year: 2021, added: day(5)})
	film(demoItem{title: "Signal from the North", year: 2026, added: day(6), poster: true, overview: "Радист слышит голос, который отвечает раньше вопроса."})
	film(demoItem{title: "Kitchen at Four", year: 2020, added: day(7), poster: true})
	film(demoItem{title: "Удивительная и совершенно правдивая история о том, как капитан Костянтинопольський искал свой остров, часть вторая, режиссёрская версия", year: 2019, added: day(8), poster: false,
		path: "Очень длинное имя папки, которое осталось от прошлого компьютера/Udivitelnaya.i.sovershenno.pravdivaya.istoriya.o.tom.kak.kapitan.iskal.svoy.ostrov.Part2.Directors.Cut.2019.2160p.WEB-DL.x265.mkv"})
	show("Сто дней у моря", 2018, 1, day(9), true, "Дневник одной набережной.", 130)
	one := []string{"Тихий", "Белый", "Последний", "Дальний", "Синий", "Старый", "Новый", "Зимний", "Ночной", "Первый", "Чужой", "Пустой", "Медный"}
	two := []string{"берег", "город", "поезд", "сад", "мост", "дом", "ветер", "снег", "рынок", "голос", "остров", "круг", "экран", "завод", "двор", "вокзал", "театр", "архив", "пляж", "лес", "маяк", "урок", "обед", "рейс", "час", "ключ", "камень", "след", "полдень", "вечер", "словарь", "мотор", "этюд"}
	for i := 0; len(w.items) < 411; i++ {
		film(demoItem{title: one[i%len(one)] + " " + two[(i*5+i/len(one))%len(two)], year: 1960 + i*7%66, added: day(11 + i), poster: i%6 != 4, backdrop: i%3 == 0, overview: "Короткая история с хорошим концом."})
	}
	for i := range 35 {
		show(two[i%len(two)]+" и соседи", 1995+i%30, 1, day(20+i*9), i%5 != 1, "", 6+i%5)
	}
	slices.SortStableFunc(w.items, func(a, b *demoItem) int { return b.added.Compare(a.added) })
	return w
}

func (x *demoItem) size(file string) int64 {
	if strings.HasSuffix(file, ".srt") {
		return 88_000
	}
	return int64(len(file))*71_000_000 + int64(x.minutes)*48_000_000
}

func (x *demoItem) json() map[string]any {
	m := map[string]any{"id": x.id, "kind": x.kind, "title": x.title, "library_id": x.library, "path": x.path, "added_ms": x.added.UnixMilli(), "has_poster": x.poster, "has_backdrop": x.backdrop,
		"versions": 1 + len(x.copies), "uid": "demo:" + x.id, "sources": []any{}}
	if x.minutes > 0 {
		m["duration_ms"] = x.minutes * 60_000
	}
	for k, v := range map[string]int{"year": x.year, "episode": x.episode} {
		if v > 0 {
			m[k] = v
		}
	}
	if x.kind == "episode" {
		m["season"], m["show_id"] = x.season, x.parent
	}
	for k, v := range map[string]string{"overview": x.overview, "original_title": x.original} {
		if v != "" {
			m[k] = v
		}
	}
	return m
}

// find gives an item and, for an episode, its show.
func (w *demoWall) find(id string) (x, of *demoItem) {
	for _, i := range w.items {
		if i.id == id {
			return i, nil
		}
		for _, e := range i.episodes {
			if e.id == id {
				return e, i
			}
		}
	}
	return nil, nil
}

func (w *demoWall) entries(x *demoItem) []map[string]any {
	list := []map[string]any{}
	add := func(x *demoItem, file, reason string) {
		list = append(list, map[string]any{"library_id": x.library, "path": file, "folder": false, "size": x.size(file), "reason": reason})
	}
	if x.kind == "show" {
		for _, e := range x.episodes {
			add(e, e.path, "media")
		}
		return append(list, map[string]any{"library_id": x.library, "path": x.path, "folder": true, "size": 0, "reason": "folder"})
	}
	for _, f := range append([]string{x.path}, x.copies...) {
		add(x, f, "media")
	}
	for _, f := range x.beside {
		add(x, f, "satellite")
	}
	return list
}

// serve adds the answers to mux and returns what stands before it: a few
// requests are about films known here and the rest are for the other tabs.
func (w *demoWall) serve(mux *http.ServeMux) http.Handler {
	out := w.lib.out
	on := func(m *http.ServeMux, pattern string, fn func(http.ResponseWriter, *http.Request)) {
		m.HandleFunc(pattern, func(rw http.ResponseWriter, r *http.Request) {
			w.lib.mu.Lock()
			defer w.lib.mu.Unlock()
			fn(rw, r)
		})
	}
	on(mux, "GET /api/v1/libraries", func(rw http.ResponseWriter, _ *http.Request) {
		list := []any{}
		for _, l := range w.lib.libs {
			movies, shows := 0, 0
			for _, x := range w.items {
				if x.library == l["id"] && x.kind == "movie" {
					movies++
				} else if x.library == l["id"] {
					shows++
				}
			}
			list = append(list, map[string]any{"id": l["id"], "name": l["name"], "kind": "local", "movies": movies, "shows": shows})
		}
		out(rw, map[string]any{"server_id": "demo", "libraries": list})
	})
	on(mux, "GET /api/v1/items", func(rw http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		offset, _ := strconv.Atoi(q.Get("offset"))
		limit, err := strconv.Atoi(q.Get("limit"))
		if err != nil {
			limit = 100
		}
		kind := cmp.Or(q.Get("kind"), "movie") // as the real one
		all := []any{}
		for _, x := range w.items {
			if kind == x.kind && (q.Get("library") == "" || q.Get("library") == strconv.Itoa(x.library)) {
				all = append(all, x.json())
			}
		}
		offset = min(offset, len(all))
		out(rw, map[string]any{"total": len(all), "offset": offset, "items": all[offset:min(len(all), offset+limit)]})
	})
	on(mux, "GET /api/v1/items/{id}", func(rw http.ResponseWriter, r *http.Request) {
		x, _ := w.find(r.PathValue("id"))
		if x == nil {
			demoMediaRefuse(rw, http.StatusNotFound, "no such item")
			return
		}
		ratings, episodes, genres := []any{}, []any{}, x.genres
		if x.score > 0 {
			ratings = append(ratings, map[string]any{"provider": "tmdb", "value": x.score, "votes": 812})
		}
		for _, e := range x.episodes {
			episodes = append(episodes, e.json())
		}
		if genres == nil {
			genres = []string{}
		}
		out(rw, map[string]any{"item": x.json(), "genres": genres, "has_logo": false, "ratings": ratings, "provider_ids": []any{}, "people": []any{}, "episodes": episodes})
	})
	on(mux, "GET /api/v1/items/{id}/images/{kind}", func(rw http.ResponseWriter, r *http.Request) {
		x, _ := w.find(r.PathValue("id"))
		if x == nil || (r.PathValue("kind") == "poster" && !x.poster) || (r.PathValue("kind") == "backdrop" && !x.backdrop) {
			demoMediaRefuse(rw, http.StatusNotFound, "no picture")
			return
		}
		rw.Header().Set("Content-Type", "image/svg+xml")
		fmt.Fprint(rw, demoFilmPicture(x, r.PathValue("kind") == "backdrop"))
	})
	on(mux, "GET /api/v1/search", func(rw http.ResponseWriter, r *http.Request) {
		q := strings.ToLower(r.URL.Query().Get("q"))
		got := []any{}
		for _, x := range w.items {
			if strings.Contains(strings.ToLower(x.title+" "+x.original), q) {
				got = append(got, x.json())
			}
		}
		for _, x := range w.items {
			for _, e := range x.episodes {
				if strings.Contains(strings.ToLower(e.title), q) {
					got = append(got, e.json())
				}
			}
		}
		limit, err := strconv.Atoi(r.URL.Query().Get("limit"))
		if err != nil {
			limit = 30
		}
		out(rw, map[string]any{"total": len(got), "offset": 0, "items": got[:min(len(got), limit)]})
	})
	picked := func(r *http.Request) []*demoItem {
		var in struct{ Items []string }
		_ = json.NewDecoder(r.Body).Decode(&in)
		var list []*demoItem
		for _, id := range in.Items {
			if x, _ := w.find(id); x != nil {
				list = append(list, x)
			}
		}
		return list
	}
	on(mux, "POST /api/v1/deletions/plan", func(rw http.ResponseWriter, r *http.Request) {
		list, size := []map[string]any{}, int64(0)
		for _, x := range picked(r) {
			list = append(list, w.entries(x)...)
		}
		if len(list) == 0 {
			demoMediaRefuse(rw, http.StatusNotFound, "no such item")
			return
		}
		for _, e := range list {
			if n, ok := e["size"].(int64); ok {
				size += n
			}
		}
		out(rw, map[string]any{"entries": list, "size": size, "trash_days": 30})
	})
	on(mux, "POST /api/v1/deletions", func(rw http.ResponseWriter, r *http.Request) {
		list, now := []map[string]any{}, time.Now()
		for _, x := range picked(r) {
			_, of := w.find(x.id)
			take := w.entries(x)
			if x.kind == "show" {
				take = take[len(take)-1:] // the whole folder goes as one
			}
			for _, e := range take {
				w.next++
				id := fmt.Sprintf("w%d", w.next)
				one := map[string]any{"library_id": x.library, "id": id, "path": e["path"], "folder": e["folder"], "deleted_ms": now.UnixMilli(), "expires_ms": now.AddDate(0, 0, 30).UnixMilli()}
				list = append(list, one)
				if e["reason"] != "satellite" {
					w.gone[id] = x
				}
			}
			if of != nil {
				of.episodes = slices.DeleteFunc(of.episodes, func(e *demoItem) bool { return e == x })
			} else {
				w.items = slices.DeleteFunc(w.items, func(i *demoItem) bool { return i == x })
			}
		}
		w.lib.deletions = append(slices.Clone(list), w.lib.deletions...)
		out(rw, map[string]any{"entries": list})
	})

	front := http.NewServeMux()
	front.Handle("/", mux)
	on(front, "POST /api/v1/deletions/{lib}/{id}/restore", func(rw http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		if x := w.gone[id]; x != nil {
			delete(w.gone, id)
			if now, _ := w.find(x.id); now == nil {
				if of, _ := w.find(x.parent); of != nil {
					of.episodes = append(of.episodes, x)
					slices.SortStableFunc(of.episodes, func(a, b *demoItem) int { return (a.season*1000 + a.episode) - (b.season*1000 + b.episode) })
				} else {
					w.items = append(w.items, x)
					slices.SortStableFunc(w.items, func(a, b *demoItem) int { return b.added.Compare(a.added) })
				}
			}
		}
		w.lib.mu.Unlock()
		defer w.lib.mu.Lock()
		mux.ServeHTTP(rw, r)
	})
	// A work is a film or a show by its number.
	work := func(r *http.Request) *demoItem {
		x, _ := w.find("m" + r.PathValue("work"))
		if x == nil {
			x, _ = w.find("s" + r.PathValue("work"))
		}
		return x
	}
	pass := func(rw http.ResponseWriter, r *http.Request) {
		w.lib.mu.Unlock()
		defer w.lib.mu.Lock()
		mux.ServeHTTP(rw, r)
	}
	on(front, "POST /api/v1/review/{work}/search", func(rw http.ResponseWriter, r *http.Request) {
		x := work(r)
		if x == nil {
			pass(rw, r)
			return
		}
		var in struct{ Text string }
		_ = json.NewDecoder(r.Body).Decode(&in)
		got, kind := []any{}, "movie"
		if x.kind == "show" {
			kind = "tv"
		}
		if in.Text == x.title {
			got = append(got, demoChoice("tmdb", kind, "9"+x.id[1:], x.title, max(x.year, 1999), x.overview, true),
				demoChoice("tmdb", kind, "8"+x.id[1:], x.title, max(x.year, 1999)-41, "Старый фильм с тем же названием.", false))
		}
		for _, c := range demoKnown {
			if in.Text != x.title && strings.Contains(strings.ToLower(c["title"].(string)), strings.ToLower(in.Text)) {
				got = append(got, c)
			}
		}
		for _, c := range got {
			m := c.(map[string]any)
			w.found[m["id"].(string)] = m
		}
		out(rw, map[string]any{"choices": got})
	})
	on(front, "PUT /api/v1/review/{work}", func(rw http.ResponseWriter, r *http.Request) {
		x := work(r)
		if x == nil {
			pass(rw, r)
			return
		}
		var in struct{ Decision, ID string }
		_ = json.NewDecoder(r.Body).Decode(&in)
		if c := w.found[in.ID]; in.Decision == "choose" && c != nil {
			x.title, x.year, x.overview, x.original, x.poster = c["title"].(string), c["year"].(int), c["overview"].(string), "", true
		} else if in.Decision == "own_video" {
			// As the real one: home videos are never among the items.
			w.items = slices.DeleteFunc(w.items, func(i *demoItem) bool { return i == x })
		}
		rw.WriteHeader(http.StatusNoContent)
	})
	return front
}

// demoFilmPicture draws a cover or a wide picture: a sky, a light, two hills and
// what stands on them, each film its own.
func demoFilmPicture(x *demoItem, wide bool) string {
	n, _ := strconv.Atoi(x.id[1:])
	r := rand.New(rand.NewSource(int64(n) * 7919))
	wd, ht := 240, 360
	if wide {
		wd, ht = 1280, 720
	}
	hue := (n*137 + 200) % 360
	var b strings.Builder
	fmt.Fprintf(&b, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d"><defs><linearGradient id="s" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="hsl(%d 42%% 15%%)"/><stop offset=".62" stop-color="hsl(%d 46%% 38%%)"/><stop offset="1" stop-color="hsl(%d 62%% 62%%)"/></linearGradient></defs><rect width="%d" height="%d" fill="url(#s)"/>`, wd, ht, hue, (hue+20)%360, (hue+55)%360, wd, ht)
	for range wd / 8 {
		fmt.Fprintf(&b, `<circle cx="%d" cy="%d" r="%.1f" fill="#fff" fill-opacity="%.2f"/>`, r.Intn(wd), r.Intn(ht/2), .4+r.Float64()*.9, .25+r.Float64()*.5)
	}
	fmt.Fprintf(&b, `<circle cx="%d" cy="%d" r="%d" fill="hsl(%d 80%% 86%%)" fill-opacity=".9"/>`, wd/5+r.Intn(wd*3/5), ht/4+r.Intn(ht/5), ht/14+r.Intn(ht/12), (hue+60)%360)
	for layer, light := range []int{24, 14, 7} {
		base := ht*(56+layer*13)/100 + r.Intn(ht/20)
		fmt.Fprintf(&b, `<path fill="hsl(%d 38%% %d%%)" d="M0 %d`, (hue+12*layer)%360, light, base)
		step := wd / 6
		for at := 0; at < wd+step; at += step {
			fmt.Fprintf(&b, ` q%d %d %d %d`, step/2, -r.Intn(ht/7), step, r.Intn(ht/24)-ht/48)
		}
		fmt.Fprintf(&b, ` V%d H0z"/>`, ht)
		if layer == 1 {
			for range 2 + r.Intn(4) {
				at, tall := r.Intn(wd), ht/12+r.Intn(ht/7)
				fmt.Fprintf(&b, `<path fill="hsl(%d 38%% 9%%)" d="M%d %dv-%dl%d -%dl%d %dv%dz"/><rect x="%d" y="%d" width="%d" height="%d" fill="hsl(45 90%% 72%%)"/>`, hue, at, base+ht/10, tall, ht/40, ht/36, ht/40, ht/36, tall, at+ht/60, base+ht/10-tall+ht/60, ht/60, ht/50)
			}
		}
	}
	if !wide {
		words, lines := strings.Fields(x.title), []string{}
		for _, word := range words {
			if k := len(lines) - 1; k >= 0 && len([]rune(lines[k]))+len([]rune(word)) < 13 {
				lines[k] += " " + word
			} else {
				lines = append(lines, word)
			}
		}
		for i, l := range lines[:min(4, len(lines))] {
			fmt.Fprintf(&b, `<text x="20" y="%d" font-family="sans-serif" font-weight="700" font-size="26" fill="#fff">%s</text>`, 344-28*(min(4, len(lines))-1-i), l)
		}
	}
	b.WriteString(`</svg>`)
	return b.String()
}
