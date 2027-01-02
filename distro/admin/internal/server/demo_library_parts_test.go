// SPDX-License-Identifier: MPL-2.0

package server

import (
	"cmp"
	"encoding/json"
	"fmt"
	"hash/fnv"
	"maps"
	"net/http"
	"path"
	"slices"
	"strings"
	"sync"
	"time"
)

// The media server of the demo behind the tabs of the library: folders, what
// was not recognised, devices and the trash. What is done there stays done
// until the demo is started again. The answers are those of
// server/openapi.json; the covers are drawn here.

type demoLibrary struct {
	mu        sync.Mutex
	libs      []map[string]any
	scan      time.Time
	scanning  int
	review    []map[string]any
	devices   []map[string]any
	deletions []map[string]any
	out       func(http.ResponseWriter, any)
}

const demoMediaRoot = "/var/srv/media"

// demoMediaFolders is what lies in the share "Media".
var demoMediaFolders = map[string][]string{
	demoMediaRoot:                                       {"Camera", "media", "safe", "Мультфильмы"},
	demoMediaRoot + "/media":                            {"films", "home", "music", "Archive of the family, digitised from tapes", "Концерты"},
	demoMediaRoot + "/media/films":                      {"Night Harbour (2024)", "Paper Lanterns (2022)"},
	demoMediaRoot + "/media/music":                      {"Albums", "Live"},
	demoMediaRoot + "/media/Концерты":                   {"2024", "2025"},
	demoMediaRoot + "/safe":                             {"Courses"},
	demoMediaRoot + "/Camera":                           {},
	demoMediaRoot + "/Мультфильмы":                      {"Студия"},
	demoMediaRoot + "/media/films/Night Harbour (2024)": {},
}

func demoChoice(provider, kind, id, title string, year int, overview string, current bool) map[string]any {
	c := map[string]any{"provider": provider, "kind": kind, "id": id, "title": title, "year": year, "overview": overview, "current": current}
	if id != "19" { // one without a cover
		c["poster_url"] = "https://image.tmdb.org/t/p/w342/" + id + ".jpg"
	}
	return c
}

var demoKnown = []map[string]any{
	demoChoice("tmdb", "movie", "11", "Метрополис", 1927, "Город будущего, где внизу работают, а наверху живут.", false),
	demoChoice("tmdb", "movie", "12", "Metropolis", 2001, "A detective and his nephew look for a scientist in a city of robots.", false),
	demoChoice("tmdb", "movie", "13", "Носферату, симфония ужаса", 1922, "Молодой служащий едет в далёкий замок продать дом.", false),
	demoChoice("tmdb", "movie", "14", "Путешествие на Луну", 1902, "Астрономы летят на Луну в снаряде пушки.", false),
	demoChoice("tmdb", "tv", "15", "Маяк на краю", 2019, "Шесть человек зимуют на острове.", false),
	demoChoice("tmdb", "movie", "19", "Человек с киноаппаратом", 1929, "Один день большого города.", false),
}

func newDemoLibrary(out func(http.ResponseWriter, any)) *demoLibrary {
	now := time.Now()
	lib := func(id int, name, folder, content string, files int, more map[string]any) map[string]any {
		m := map[string]any{"id": id, "name": name, "path": demoMediaRoot + "/media/" + folder, "kind": "local", "content": content, "managed": "api",
			"files": files, "last_scan_finished_ms": now.UnixMilli() - 7_200_000, "last_error": nil, "closed_folders": 0, "closed_folder": nil, "open_command": nil, "closed_disk": false}
		maps.Copy(m, more)
		return m
	}
	entry := func(work int, kind, state, title, local string, files int, sample string, choices ...map[string]any) map[string]any {
		if choices == nil {
			choices = []map[string]any{}
		}
		item := "m"
		if kind != "movie" {
			item = "s"
		}
		return map[string]any{"work": work, "item_id": fmt.Sprintf("%s%d", item, work), "kind": kind, "state": state, "title": title, "local_title": local, "files": files, "sample_path": sample, "choices": choices}
	}
	shown := maps.Clone(demoKnown[1])
	shown["current"] = true
	dev := func(id, name, kind string, days int, revoked any) map[string]any {
		return map[string]any{"device_id": id, "name": name, "kind": kind, "fingerprint": strings.Repeat("a1", 16), "added_ms": now.AddDate(0, 0, -days).UnixMilli(), "revoked_ms": revoked}
	}
	gone := func(lib int, id, path string, folder bool, days int) map[string]any {
		at := now.AddDate(0, 0, -days)
		return map[string]any{"library_id": lib, "id": id, "path": path, "folder": folder, "deleted_ms": at.UnixMilli(), "expires_ms": at.AddDate(0, 0, 30).UnixMilli()}
	}
	return &demoLibrary{
		out: out,
		libs: []map[string]any{lib(1, "Фильмы и сериалы", "films", "video", 1204, nil), lib(2, "Home videos", "home", "personal", 86, nil),
			lib(3, "Music", "music", "music", 5310, map[string]any{"closed_folders": 2, "closed_folder": demoMediaRoot + "/media/music/Live", "open_command": "sudo setfacl -R -m g:alpha-users:rX '" + demoMediaRoot + "/media/music/Live'"})},
		review: []map[string]any{
			entry(101, "movie", "check", "Metropolis", "Метрополис", 1, "Метрополис.mkv", shown, demoKnown[0]),
			entry(102, "movie", "manual", "video 2024 old", "video 2024 old", 1, "video_2024_old.mp4"),
			entry(103, "movie", "manual", "VTS 01 1", "VTS 01 1", 1, "Диски/VTS_01_1.VOB", demoKnown[2], demoKnown[3]),
			entry(104, "show", "manual", "S01E04", "S01E04", 8, "Новое/S01E04.mkv"),
		},
		devices: []map[string]any{dev("s", "kinolune", "server", 90, nil), dev("a", "iPhone", "phone", 31, nil), dev("b", "Living room", "tv", 31, nil),
			dev("c", "Laptop", "desktop", 12, nil), dev("d", "Old phone", "phone", 80, now.UnixMilli())},
		deletions: []map[string]any{
			gone(1, "t1", "Поездка на Луну (1902)/Поездка на Луну, копия.mkv", false, 1), gone(1, "t2", "Поездка на Луну (1902)/Поездка на Луну, копия.ru.srt", false, 1),
			gone(1, "t3", "Сериалы/Маяк на краю/Season 1", true, 9), gone(2, "t4", "Черновик монтажа.mp4", false, 28),
		},
	}
}

func demoMediaRefuse(w http.ResponseWriter, status int, text string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": text})
}

func (d *demoLibrary) find(list []map[string]any, key, value string) int {
	return slices.IndexFunc(list, func(m map[string]any) bool { return fmt.Sprint(m[key]) == value })
}

// status is a scan of twelve seconds in the steps of the real one.
func (d *demoLibrary) status() any {
	var running any
	if d.scanning > 0 {
		s := time.Since(d.scan).Seconds()
		step := func(stage string, found, done int, total any) any {
			return map[string]any{"library_id": d.scanning, "stage": stage, "files_found": found, "processed": done, "total": total}
		}
		switch {
		case s < 2:
			running = step("listing", int(s*600), 0, nil)
		case s < 9:
			running = step("analyzing", 1204, int((s-2)*172), 1204)
		case s < 12:
			running = step("recognizing", 1204, 3, 3)
		default:
			if i := d.find(d.libs, "id", fmt.Sprint(d.scanning)); i >= 0 {
				d.libs[i]["last_scan_finished_ms"] = time.Now().UnixMilli()
				if d.libs[i]["files"] == 0 {
					d.libs[i]["files"] = 14
				}
			}
			d.scanning = 0
		}
	}
	return map[string]any{"scan": running, "queued_scans": 0, "metadata": nil, "last_metadata": nil, "metadata_enabled": true, "may_change_files": true, "repair": nil, "libraries": d.libs}
}

func (d *demoLibrary) start(id int) { d.scan, d.scanning = time.Now(), id }

// serve adds the answers to mux.
func (d *demoLibrary) serve(mux *http.ServeMux) {
	on := func(pattern string, fn func(http.ResponseWriter, *http.Request)) {
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodGet {
				time.Sleep(250 * time.Millisecond)
			}
			d.mu.Lock()
			defer d.mu.Unlock()
			fn(w, r)
		})
	}
	done := func(w http.ResponseWriter) { w.WriteHeader(http.StatusNoContent) }

	language := "ru-RU"
	new(demoAccount).serve(on)
	on("GET /api/v1/system/language", func(w http.ResponseWriter, _ *http.Request) { d.out(w, map[string]string{"language": language}) })
	on("PUT /api/v1/system/language", func(w http.ResponseWriter, r *http.Request) {
		var v struct{ Language string }
		_ = json.NewDecoder(r.Body).Decode(&v)
		language = v.Language
		done(w)
	})
	on("GET /api/v1/libraries/status", func(w http.ResponseWriter, _ *http.Request) { d.out(w, d.status()) })
	on("POST /api/v1/libraries/scan", func(w http.ResponseWriter, _ *http.Request) { d.start(1); w.WriteHeader(http.StatusAccepted) })
	on("POST /api/v1/libraries/{id}/scan", func(w http.ResponseWriter, r *http.Request) {
		i := d.find(d.libs, "id", r.PathValue("id"))
		if i < 0 {
			demoMediaRefuse(w, http.StatusNotFound, "no such library")
			return
		}
		d.start(d.libs[i]["id"].(int))
		w.WriteHeader(http.StatusAccepted)
	})
	on("POST /api/v1/libraries", func(w http.ResponseWriter, r *http.Request) {
		var in struct{ Name, Path, Content string }
		_ = json.NewDecoder(r.Body).Decode(&in)
		if d.find(d.libs, "path", in.Path) >= 0 {
			demoMediaRefuse(w, http.StatusConflict, "the folder belongs to a library")
			return
		}
		id := 1
		for _, l := range d.libs {
			id = max(id, l["id"].(int)+1)
		}
		lib := map[string]any{"id": id, "name": in.Name, "path": in.Path, "kind": "local", "content": cmp.Or(in.Content, "video"), "managed": "api", "files": 0,
			"last_scan_finished_ms": nil, "last_error": nil, "closed_folders": 0, "closed_folder": nil, "open_command": nil, "closed_disk": false}
		d.libs = append(d.libs, lib)
		d.start(id)
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusCreated)
		_ = json.NewEncoder(w).Encode(lib)
	})
	on("PATCH /api/v1/libraries/{id}", func(w http.ResponseWriter, r *http.Request) {
		var in map[string]any
		_ = json.NewDecoder(r.Body).Decode(&in)
		i := d.find(d.libs, "id", r.PathValue("id"))
		if i < 0 {
			demoMediaRefuse(w, http.StatusNotFound, "no such library")
			return
		}
		maps.Copy(d.libs[i], in)
		if in["content"] != nil {
			d.start(d.libs[i]["id"].(int))
		}
		d.out(w, d.libs[i])
	})
	on("DELETE /api/v1/libraries/{id}", func(w http.ResponseWriter, r *http.Request) {
		i := d.find(d.libs, "id", r.PathValue("id"))
		if i < 0 {
			demoMediaRefuse(w, http.StatusNotFound, "no such library")
			return
		}
		d.libs = slices.Delete(d.libs, i, i+1)
		done(w)
	})

	folder := func(p string) map[string]any {
		f := map[string]any{"name": path.Base(p), "path": p, "closed": false, "closed_disk": false}
		if p == demoMediaRoot+"/media/music/Live" {
			f["closed"], f["open_command"] = true, "sudo setfacl -R -m g:alpha-users:rX '"+p+"'"
		}
		return f
	}
	on("GET /api/v1/folders/roots", func(w http.ResponseWriter, _ *http.Request) {
		d.out(w, map[string]any{"roots": []any{folder(demoMediaRoot)}, "limited": true, "container": false, "account": "alpha-media"})
	})
	on("GET /api/v1/folders", func(w http.ResponseWriter, r *http.Request) {
		at := path.Clean(r.URL.Query().Get("path"))
		if at != demoMediaRoot && !strings.HasPrefix(at, demoMediaRoot+"/") || folder(at)["closed"] == true {
			demoMediaRefuse(w, http.StatusForbidden, "the folder is closed")
			return
		}
		list := []any{}
		for _, name := range demoMediaFolders[at] {
			list = append(list, folder(at+"/"+name))
		}
		got := map[string]any{"path": at, "folders": list, "truncated": false}
		if at != demoMediaRoot {
			got["parent"] = path.Dir(at)
		}
		d.out(w, got)
	})

	on("GET /api/v1/review", func(w http.ResponseWriter, _ *http.Request) {
		check := 0
		for _, x := range d.review {
			if x["state"] == "check" {
				check++
			}
		}
		d.out(w, map[string]any{"check": check, "manual": len(d.review) - check, "items": d.review})
	})
	on("GET /api/v1/review/poster", func(w http.ResponseWriter, r *http.Request) {
		sum := fnv.New32a()
		_, _ = sum.Write([]byte(r.URL.Query().Get("url")))
		n := sum.Sum32()
		w.Header().Set("Content-Type", "image/svg+xml")
		fmt.Fprintf(w, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 360"><rect width="240" height="360" fill="hsl(%d 32%% 38%%)"/><circle cx="%d" cy="120" r="54" fill="#fff" fill-opacity=".18"/><path d="M0 300l70-90 70 60 100-110v200H0z" fill="#000" fill-opacity=".3"/></svg>`, n%360, 70+n%100)
	})
	on("POST /api/v1/review/{work}/search", func(w http.ResponseWriter, r *http.Request) {
		var in struct{ Text string }
		_ = json.NewDecoder(r.Body).Decode(&in)
		q := strings.ToLower(strings.TrimSpace(in.Text))
		if q == "" {
			demoMediaRefuse(w, http.StatusBadRequest, "nothing to look for")
			return
		}
		got := []any{}
		for _, c := range demoKnown {
			if strings.Contains(strings.ToLower(c["title"].(string)), q) || strings.HasPrefix(q, "https://") && strings.Contains(q, "/"+c["id"].(string)) {
				got = append(got, c)
			}
		}
		d.out(w, map[string]any{"choices": got})
	})
	on("PUT /api/v1/review/{work}", func(w http.ResponseWriter, r *http.Request) {
		i := d.find(d.review, "work", r.PathValue("work"))
		if i < 0 {
			demoMediaRefuse(w, http.StatusNotFound, "no such work")
			return
		}
		d.review = slices.Delete(d.review, i, i+1)
		done(w)
	})

	on("GET /api/v1/devices", func(w http.ResponseWriter, _ *http.Request) {
		d.out(w, map[string]any{"family": "demo", "server_id": "s", "devices": d.devices})
	})
	on("DELETE /api/v1/devices/{id}", func(w http.ResponseWriter, r *http.Request) {
		i := d.find(d.devices, "device_id", r.PathValue("id"))
		if i < 0 {
			demoMediaRefuse(w, http.StatusNotFound, "no such device")
			return
		}
		d.devices[i]["revoked_ms"] = time.Now().UnixMilli()
		done(w)
	})
	on("POST /api/v1/pair/invite", func(w http.ResponseWriter, _ *http.Request) {
		code := fmt.Sprintf("%06d", time.Now().UnixMilli()%1_000_000)
		d.out(w, map[string]any{"code": code, "qr": "projectalpha://pair?code=" + code, "expires_ms": time.Now().Add(5 * time.Minute).UnixMilli(), "fingerprint": strings.Repeat("a1", 16)})
	})

	on("GET /api/v1/deletions", func(w http.ResponseWriter, _ *http.Request) { d.out(w, d.deletions) })
	away := func(w http.ResponseWriter, r *http.Request) {
		i := slices.IndexFunc(d.deletions, func(m map[string]any) bool {
			return m["id"] == r.PathValue("id") && fmt.Sprint(m["library_id"]) == r.PathValue("lib")
		})
		if i < 0 {
			demoMediaRefuse(w, http.StatusNotFound, "not in the trash")
			return
		}
		d.deletions = slices.Delete(d.deletions, i, i+1)
		done(w)
	}
	on("POST /api/v1/deletions/{lib}/{id}/restore", away)
	on("DELETE /api/v1/deletions/{lib}/{id}", away)
}
