// SPDX-License-Identifier: MPL-2.0

package server

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"log/slog"
	"math"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/files"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Shared folders, their files and versions of the demo: the real file helper
// and the real list of a version over folders of the test, which follow what
// is made, renamed, moved and removed in "Shared folders".

const demoMoveTime = 40 * time.Second

// demoFolders is the accounts helper with folders on the disk of the demo.
type demoFolders struct {
	Accounts
	f     *fakeAccounts
	pools string
	moved map[string]time.Time
	n     int
}

func (d *demoFolders) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	d.f.mu.Lock()
	defer d.f.mu.Unlock()
	d.tick()
	at := func() (int, error) {
		i := slices.IndexFunc(d.f.settings.Folders, func(f samba.Folder) bool { return f.ID == req.Folder.ID })
		if i < 0 {
			return i, fmt.Errorf("%w: no such folder", privhelper.ErrNotFound)
		}
		return i, nil
	}
	taken := func(name, but string) bool {
		return slices.ContainsFunc(d.f.settings.Folders, func(f samba.Folder) bool { return f.ID != but && strings.EqualFold(f.Name, name) })
	}
	refuse := func(why string) (privhelper.Response, error) {
		return privhelper.Response{}, fmt.Errorf("%w: %s", privhelper.ErrConflict, why)
	}
	switch req.Op {
	case privhelper.OpFolderCreate:
		x := *req.Folder
		if taken(x.Name, "") {
			return refuse("name_taken")
		}
		d.n++
		x.ID, x.Dir = fmt.Sprintf("0b0b0b0b%04x", d.n), x.Name
		if _, err := os.Stat(x.Path(d.pools)); err == nil && !req.Adopt {
			return refuse("files_there")
		}
		if err := os.MkdirAll(filepath.Join(x.Path(d.pools), samba.Trash), 0o770); err != nil {
			return privhelper.Response{}, err
		}
		d.f.settings.Folders = append(slices.Clone(d.f.settings.Folders), x)
	case privhelper.OpFolderSet, privhelper.OpFolderMove, privhelper.OpFolderDelete:
		i, err := at()
		if err != nil {
			return privhelper.Response{}, err
		}
		list := slices.Clone(d.f.settings.Folders)
		switch req.Op {
		case privhelper.OpFolderSet:
			if taken(req.Folder.Name, req.Folder.ID) {
				return refuse("name_taken")
			}
			x := *req.Folder
			x.Pool, x.Dir, x.MoveError = list[i].Pool, list[i].Dir, list[i].MoveError
			list[i] = x
		case privhelper.OpFolderMove:
			list[i].MoveTo, list[i].MoveError = req.Folder.Pool, ""
			d.moved[list[i].ID] = time.Now()
		default:
			if req.Erase {
				if a, ok := accounts[req.Actor]; !ok || a.pass != req.ActorPassword {
					return privhelper.Response{}, fmt.Errorf("%w: wrong administrator password", privhelper.ErrDenied)
				}
				_ = os.RemoveAll(list[i].Path(d.pools))
			}
			list = slices.Delete(list, i, i+1)
		}
		d.f.settings.Folders = list
	case privhelper.OpSharingGet, privhelper.OpSharingSet:
		if req.Op == privhelper.OpSharingSet {
			folders := d.f.settings.Folders
			d.f.settings = *req.Settings
			d.f.settings.Folders = folders
		}
	default:
		d.f.mu.Unlock()
		defer d.f.mu.Lock()
		return d.Accounts.Do(ctx, req)
	}
	s, states := d.f.settings, map[string]privhelper.FolderState{}
	for _, f := range s.Folders {
		if t, ok := d.moved[f.ID]; ok {
			states[f.ID] = privhelper.FolderState{Moved: demoMoved(time.Since(t), f)}
		}
	}
	return privhelper.Response{OK: true, Settings: &s, FolderStates: states}, nil
}

// tick moves the folders on: copied while people work in them, closed for the
// last look, then in their place with the versions coming after (DIST-072).
func (d *demoFolders) tick() {
	for i, f := range d.f.settings.Folders {
		t, ok := d.moved[f.ID]
		if !ok {
			continue
		}
		list := slices.Clone(d.f.settings.Folders)
		switch age := time.Since(t); {
		case age > demoMoveTime:
			delete(d.moved, f.ID)
			list[i].Carry = nil
			fallthrough
		case age > demoCarryAt:
			if f.MoveTo == "" {
				break
			}
			to := f.Settled()
			to.Pool = f.MoveTo
			if os.MkdirAll(filepath.Dir(to.Path(d.pools)), 0o770) == nil && os.Rename(f.Path(d.pools), to.Path(d.pools)) == nil {
				if f.Versions && age <= demoMoveTime {
					to.Carry = &samba.Carry{Pool: f.Pool, Dir: f.Dir}
				}
				list[i] = to
			}
		case age > demoCloseAt:
			list[i].MoveClosed = true
		}
		d.f.settings.Folders = list
	}
}

// places of a person: those of samba.Settings and, over folders of the demo,
// the personal one and Media.
func (d *demoFolders) places(s samba.Settings, user string) []files.Place {
	own := func(id, kind, dir string, versions bool) files.Place {
		x := samba.Settings{Folders: []samba.Folder{{ID: id, Name: id, Pool: "system", Dir: dir, Everyone: samba.Write, Trash: true, Versions: versions}}}
		p := files.PlacesUnder(d.pools, x, user)[0]
		p.Kind, p.Name = kind, ""
		return p
	}
	return append([]files.Place{own("home", files.KindHome, "users/"+user, false), own("media", files.KindMedia, "media", true)}, files.PlacesUnder(d.pools, s, user)...)
}

// demoVersions is the storage helper whose versions are on the disk of the
// demo, and which moves a library (DIST-048) in demoMoveTime.
type demoVersions struct {
	Accounts
	folders *demoFolders
	m       *snapshots.Manager
	move    *privhelper.LibraryMove
	at      time.Time
}

func (d *demoVersions) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	out := func() (privhelper.Response, error) {
		if d.move == nil {
			return privhelper.Response{OK: true}, nil
		}
		m := *d.move
		if m.Moved = time.Since(d.at).Seconds() / demoMoveTime.Seconds(); m.Moved >= 1 {
			m.Moved, m.Phase, m.To = 1, privhelper.PhaseDone, m.Pool+"/"+filepath.Base(m.From)
		}
		return privhelper.Response{OK: true, LibraryMove: &m}, nil
	}
	switch req.Op {
	case privhelper.OpFolderCreate, privhelper.OpFolderSet, privhelper.OpFolderMove, privhelper.OpFolderDelete:
		return d.folders.Do(ctx, req)
	case privhelper.OpLibraryMove:
		return out()
	case privhelper.OpLibraryMoveStart:
		m := *req.Library
		m.ID, m.Phase = "abc", privhelper.PhaseCopying
		d.move, d.at = &m, time.Now()
		return out()
	case privhelper.OpLibraryMoveStop:
		d.move = nil
		return out()
	case privhelper.OpSnapshotFiles:
		// What has no folder there comes from the plain fake, as before.
		l, err := d.m.Browse(req.Pool, req.Subvolume, req.Snapshot, req.Path)
		if err == nil {
			return privhelper.Response{OK: true, Files: &l}, nil
		}
		if req.Path != "" {
			return privhelper.Response{}, fmt.Errorf("%w: no such folder", privhelper.ErrNotFound)
		}
	}
	return d.Accounts.Do(ctx, req)
}

// demoFiles is called by demoRich after demoHome.
func demoFiles(t *testing.T, e *env) {
	t.Helper()
	f := e.srv.Accounts.(demoAccounts).fakeAccounts
	root := t.TempDir()
	d := &demoFolders{Accounts: e.srv.Accounts, f: f, pools: filepath.Join(root, "pools"), moved: map[string]time.Time{}}
	if !demoPlain() {
		f.settings.Folders = append(f.settings.Folders,
			samba.Folder{ID: "0a0a0a0a0a04", Name: "A very long name of a folder for work", Pool: "media", Dir: "work", Everyone: samba.Read, Versions: true},
			samba.Folder{ID: "0a0a0a0a0a05", Name: "Downloads", Pool: "media", Dir: "downloads", Everyone: samba.Write})
	}
	now := time.Now()
	put := func(p string, b []byte, age time.Duration) {
		t.Helper()
		p = filepath.Join(d.pools, p)
		if os.MkdirAll(filepath.Dir(p), 0o770) != nil || os.WriteFile(p, b, 0o660) != nil || os.Chtimes(p, now, now.Add(-age)) != nil {
			t.Fatal("demo files")
		}
	}
	dots := func(n int) []byte { return bytes.Repeat([]byte{'.'}, n) }
	const day = 24 * time.Hour
	for _, x := range f.settings.Folders {
		if err := os.MkdirAll(filepath.Join(x.Path(d.pools), samba.Trash), 0o770); err != nil {
			t.Fatal(err)
		}
	}
	docs, photo := "safe/shares/docs/", "media/shares/photo/"
	put(docs+"Договор аренды.pdf", dots(481_200), 9*day)
	put(docs+"budget-2026.xlsx", dots(48_123), 2*time.Hour)
	put(docs+"письмо.odt", dots(20_480), 30*day)
	put(docs+"Список дел.txt", []byte("Позвонить в сервис\nЗабрать книги\nКупить лампу <b>не жирным</b>\n"), 3*day)
	put(docs+".hidden", dots(12), day)
	put(docs+"A very long name of a document that somebody saved without thinking about how wide the page is (final version 3).docx", dots(91_000), 40*day)
	put(docs+"Квитанции/2026-11.pdf", dots(120_000), 50*day)
	put(docs+"Квитанции/2026-12.pdf", dots(118_000), 20*day)
	put("safe/shares/secret/keys.txt", dots(320), day)
	for i, name := range []string{"Море", "Горы", "Озеро", "Вечер", "Дорога", "Осень"} {
		put(photo+name+".jpg", demoPicture(i), time.Duration(i+1)*day)
	}
	put(photo+"Сломанная.jpg", dots(4_000), 8*day)
	put(photo+"Отпуск 2026/Берег.jpg", demoPicture(7), 90*day)
	put(photo+"Отпуск 2026/Причал.jpg", demoPicture(8), 91*day)
	put(photo+"Голос.wav", demoSound(), 12*day)
	if clip := demoClip(t); clip != nil {
		put(photo+"Прогулка.webm", clip, 11*day)
	}
	put("system/shares/users/anna/Заметки.md", []byte("# Заметки\n\nТолько для меня.\n"), 5*day)
	put("system/shares/users/anna/Билеты/Поезд.pdf", dots(210_000), 6*day)
	put("system/shares/users/boris/Черновик.txt", []byte("Черновик\n"), day)
	put("system/shares/media/media/films/Night Harbour (2024).mkv", dots(2_400_000), 20*day)
	put("system/shares/media/media/films/Paper Lanterns (2022).mkv", dots(1_900_000), 22*day)
	put("system/shares/media/media/music/Live/01.flac", dots(800_000), 60*day)

	// Versions: a file that has changed since, one that is gone, one the same.
	st, ok := e.srv.Storage.(*demoStorage)
	if !ok {
		t.Fatal("the storage of the demo")
	}
	st.mu.Lock()
	for _, x := range slices.Clone(st.subs) {
		if x.Subvolume != samba.FoldersDir {
			continue
		}
		safe := x
		safe.Pool = "safe"
		st.subs = append(st.subs, safe)
		for i, s := range x.Snapshots {
			old, same := time.Duration(i+3)*day, 9*day
			at := "safe/snapshots/shares/" + s.ID + "/docs/"
			put(at+"budget-2026.xlsx", dots(40_000-i*900), old)
			put(at+"Смета ремонта.odt", dots(33_000), 60*day)
			put(at+"Договор аренды.pdf", dots(481_200), same)
			put(at+"Список дел.txt", []byte("Позвонить в сервис\n"), old)
			put(at+"Квитанции/2026-11.pdf", dots(120_000), 50*day)
			put(at+"Квитанции/2026-10.pdf", dots(99_000), 80*day)
		}
	}
	st.mu.Unlock()
	paths := storage.DefaultPaths
	paths.Pools = d.pools
	e.srv.Storage = &demoVersions{Accounts: e.srv.Storage, folders: d, m: &snapshots.Manager{Paths: paths, Dir: root, Now: time.Now,
		Usage: func(string) (uint64, uint64, bool) { return 4e12, 1e12, true }}}
	e.srv.Accounts = d

	demoFileHelper(t, e, root, d)
}

// demoFileHelper is the real helper on a socket, without becoming anybody.
func demoFileHelper(t *testing.T, e *env, root string, d *demoFolders) {
	passwd, group := filepath.Join(root, "passwd"), filepath.Join(root, "group")
	if os.WriteFile(passwd, []byte("anna:x:1000:1000::/:/bin/sh\nboris:x:1001:1001::/:/bin/sh\n"), 0o600) != nil ||
		os.WriteFile(group, []byte("anna:x:1000:\nboris:x:1001:\nwheel:x:10:anna\nalpha-users:x:980:anna,boris\n"), 0o600) != nil {
		t.Fatal("demo accounts")
	}
	key := bytes.Repeat([]byte{7}, 32)
	e.ver.ticket = func(user string, uid int) string { return authhelper.NewTicket(key, user, uid, time.Now()) }
	h := files.Helper{
		Key: key, Accounts: auth.GroupFiles{Passwd: []string{passwd}, Group: []string{group}},
		Become: func(int, int, []int) error { return nil }, Log: slog.New(slog.NewTextHandler(io.Discard, nil)),
		Settings: func() (samba.Settings, error) {
			d.f.mu.Lock()
			defer d.f.mu.Unlock()
			return d.f.settings, nil
		},
		Places: d.places,
	}
	sock := filepath.Join(root, "s")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); _ = h.Serve(context.Background(), c) }()
		}
	}()
	e.srv.Files = &files.Client{Socket: sock}
}

// demoPicture draws hills under a sky.
func demoPicture(n int) []byte {
	const w, h = 960, 640
	sky := [][2]color.RGBA{{{40, 70, 110, 255}, {226, 170, 130, 255}}, {{70, 110, 150, 255}, {214, 222, 226, 255}}, {{24, 44, 66, 255}, {120, 150, 160, 255}}, {{60, 30, 60, 255}, {236, 140, 90, 255}}}[n%4]
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	mix := func(a, b uint8, v float64) uint8 { return uint8(float64(a) + (float64(b)-float64(a))*v) }
	for x := range w {
		fx := float64(x) / w * math.Pi
		far := 330 + 70*math.Sin(fx*(1.5+float64(n%3))+float64(n)) + 18*math.Sin(fx*9+float64(n))
		near := 470 + 60*math.Sin(fx*(1+float64(n%2))+float64(n)*2)
		for y := range h {
			c, v := color.RGBA{A: 255}, float64(y)/h
			c.R, c.G, c.B = mix(sky[0].R, sky[1].R, v*1.4), mix(sky[0].G, sky[1].G, v*1.4), mix(sky[0].B, sky[1].B, v*1.4)
			if v*1.4 > 1 {
				c = sky[1]
			}
			switch {
			case float64(y) > near:
				c = color.RGBA{22, 34, 36, 255}
			case float64(y) > far:
				c = color.RGBA{58, 78, 84, 255}
			}
			img.SetRGBA(x, y, c)
		}
	}
	var b bytes.Buffer
	_ = jpeg.Encode(&b, img, &jpeg.Options{Quality: 84})
	return b.Bytes()
}

// demoSound is three seconds of a quiet tone.
func demoSound() []byte {
	const rate, n = 8000, 24000
	b := []byte("RIFF")
	b = binary.LittleEndian.AppendUint32(b, 36+2*n)
	b = append(b, "WAVEfmt "...)
	for _, v := range []any{uint32(16), uint16(1), uint16(1), uint32(rate), uint32(2 * rate), uint16(2), uint16(16)} {
		b, _ = binary.Append(b, binary.LittleEndian, v)
	}
	b = append(b, "data"...)
	b = binary.LittleEndian.AppendUint32(b, 2*n)
	for i := range n {
		b = binary.LittleEndian.AppendUint16(b, uint16(int16(3000*math.Sin(float64(i)*2*math.Pi*330/rate))))
	}
	return b
}

// demoClip is a short video, if this computer has ffmpeg to make one.
func demoClip(t *testing.T) []byte {
	out := filepath.Join(t.TempDir(), "clip.webm")
	cmd := exec.Command("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "gradients=size=640x360:rate=12:duration=4:c0=0x28466e:c1=0xe2aa82:speed=0.02,format=yuv420p", "-c:v", "libvpx", "-b:v", "300k", out)
	if cmd.Run() != nil {
		return nil
	}
	b, _ := os.ReadFile(out)
	return b
}
