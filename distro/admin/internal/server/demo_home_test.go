// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"fmt"
	"math/rand"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// demoAccounts is the helper of the demo with a family in it and folders
// whose rights really change.
type demoAccounts struct{ *fakeAccounts }

func (d demoAccounts) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	if req.Op != privhelper.OpFolderSet && req.Op != privhelper.OpFolderDelete {
		return d.fakeAccounts.Do(ctx, req)
	}
	time.Sleep(400 * time.Millisecond) // the real one rewrites the settings of Samba
	d.mu.Lock()
	defer d.mu.Unlock()
	i := slices.IndexFunc(d.settings.Folders, func(f samba.Folder) bool { return f.ID == req.Folder.ID })
	if i < 0 {
		return privhelper.Response{}, fmt.Errorf("%w: no such folder", privhelper.ErrNotFound)
	}
	folders := slices.Clone(d.settings.Folders)
	if req.Op == privhelper.OpFolderDelete {
		folders = slices.Delete(folders, i, i+1)
	} else {
		x, was := *req.Folder, folders[i]
		x.Pool, x.Dir = was.Pool, was.Dir
		folders[i] = x
	}
	d.settings.Folders = folders
	s := d.settings
	return privhelper.Response{OK: true, Settings: &s}, nil
}

func demoHome(e *env) {
	f, ok := e.srv.Accounts.(*fakeAccounts)
	if !ok {
		return
	}
	f.users[0].FullName, f.users[1].FullName = "Анна", "Борис"
	f.users = append(f.users, privhelper.User{Name: "olha", FullName: "Ольга-Вікторія Костянтинопольська", UID: 1003, NAS: true, Samba: true},
		privhelper.User{Name: "backup-operator", UID: 1004})
	f.settings.Folders = []samba.Folder{
		{ID: "0a0a0a0a0a01", Name: "Документи", Pool: "safe", Dir: "docs", Everyone: samba.Write, Trash: true, Versions: true, People: map[string]string{"olha": samba.Read}},
		{ID: "0a0a0a0a0a02", Name: "Secret", Pool: "safe", Dir: "secret", Everyone: samba.None, People: map[string]string{"anna": samba.Write}},
		{ID: "0a0a0a0a0a03", Name: "Семейные фото", Pool: "media", Dir: "photo", Everyone: samba.Read, Trash: true, People: map[string]string{"anna": samba.Write}},
	}
	e.srv.Accounts = demoAccounts{f}
}

// demoAround is what the media server says of the devices of the home.
func demoAround(mux *http.ServeMux, out func(http.ResponseWriter, any)) {
	dev := func(id, name, kind string, revoked any) map[string]any {
		return map[string]any{"device_id": id, "name": name, "kind": kind, "fingerprint": strings.Repeat("a1", 16), "added_ms": time.Now().AddDate(0, -1, 0).UnixMilli(), "revoked_ms": revoked}
	}
	mux.HandleFunc("GET /api/v1/system/activity", func(w http.ResponseWriter, _ *http.Request) {
		out(w, map[string]any{"busy": true, "sessions": 2, "reason": "playback"})
	})
	mux.HandleFunc("GET /api/v1/devices", func(w http.ResponseWriter, _ *http.Request) {
		out(w, map[string]any{"family": "demo", "devices": []any{dev("s", "kinolune", "server", nil), dev("a", "iPhone", "phone", nil), dev("b", "Living room", "tv", nil),
			dev("c", "Laptop", "desktop", nil), dev("d", "Old phone", "phone", time.Now().UnixMilli())}})
	})
	// Squares like those of a code; it leads nowhere.
	const size = 33
	r := rand.New(rand.NewSource(64))
	var path strings.Builder
	eye := func(x, y int) bool {
		for _, c := range [][2]int{{4, 4}, {size - 11, 4}, {4, size - 11}} {
			if dx, dy := x-c[0], y-c[1]; dx >= -1 && dx <= 7 && dy >= -1 && dy <= 7 {
				ring := max(max(3-dx, dx-3), max(3-dy, dy-3))
				return ring == 3 || ring <= 1
			}
		}
		return r.Intn(2) == 0
	}
	for y := 4; y < size-4; y++ {
		for x := 4; x < size-4; x++ {
			if eye(x, y) {
				fmt.Fprintf(&path, "M%d %dh1v1h-1z", x, y)
			}
		}
	}
	mux.HandleFunc("GET /api/v1/system/network", func(w http.ResponseWriter, _ *http.Request) {
		out(w, map[string]any{"open_to_lan": true, "announced": true, "addresses": []string{"http://192.168.1.20:8096"}, "app_address": "192.168.1.20:8096",
			"app_page": "http://192.168.1.20:8096/app", "qr": map[string]any{"size": size, "path": path.String()}})
	})
}
