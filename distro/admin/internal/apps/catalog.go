// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"crypto/rand"
	"embed"
	"errors"
	"fmt"
	"maps"
	"path"
	"slices"
	"strconv"
	"strings"
	"sync"

	"go.yaml.in/yaml/v3"
)

//go:embed catalog/*.yaml
var catalogFS embed.FS

// Entry of the catalog: a Compose file with what people read about it.
type Entry struct {
	ID       string `json:"id" yaml:"-"`
	Title    string `json:"title" yaml:"-"`
	Category string `json:"category"`
	License  string `json:"license"`
	Site     string `json:"site"`
	// Web: the port of its page before others took it.
	Web struct {
		Port int    `json:"port"`
		Path string `json:"path,omitempty"`
	} `json:"web"`
	// Memory it works well with, for the hint; not a limit.
	Memory string `json:"memory,omitempty"`
	// What it is, in two or three words.
	What  map[string]string `json:"what"`
	About map[string]string `json:"about"`
	// First: what to do at the first sign-in.
	First map[string]string `json:"first,omitempty"`
	// PasswordInLog: it writes its first password into its log.
	PasswordInLog bool                   `json:"password_in_log,omitempty" yaml:"password_in_log"`
	Folders       map[string]FolderField `json:"folders,omitempty"`
	compose       []byte
}

// FolderField is a folder that the app asks for.
type FolderField struct {
	Optional bool              `json:"optional,omitempty"`
	Write    bool              `json:"write,omitempty"`
	About    map[string]string `json:"about" yaml:",inline"`
	// Mounts: where the app looks for it, to give the folder later too.
	Mounts []FolderMount `json:"mounts,omitempty" yaml:"-"`
}

// FolderMount is the place of a folder in one container.
type FolderMount struct {
	Service string `json:"service"`
	Target  string `json:"target"`
}

// Categories of the catalog, in the order of the page.
var Categories = []string{"photos", "files", "downloads", "reading", "home", "tools"}

var loadCatalog = sync.OnceValues(func() ([]Entry, error) {
	files, err := catalogFS.ReadDir("catalog")
	if err != nil {
		return nil, err
	}
	var out []Entry
	for _, f := range files {
		b, err := catalogFS.ReadFile("catalog/" + f.Name())
		if err != nil {
			return nil, err
		}
		var file struct {
			Name     string `yaml:"name"`
			Meta     Entry  `yaml:"x-kinolune"`
			Services map[string]struct {
				Volumes []string `yaml:"volumes"`
			} `yaml:"services"`
		}
		if err := yaml.Unmarshal(b, &file); err != nil {
			return nil, fmt.Errorf("%s: %w", f.Name(), err)
		}
		e := file.Meta
		e.ID, e.Title, e.compose = strings.TrimSuffix(f.Name(), path.Ext(f.Name())), file.Name, b
		for _, service := range slices.Sorted(maps.Keys(file.Services)) {
			for _, v := range file.Services[service].Volumes {
				key, rest, ok := strings.Cut(strings.TrimPrefix(v, "${folder:"), "}:")
				if f, known := e.Folders[key]; ok && known {
					target, _, _ := strings.Cut(rest, ":")
					f.Mounts = append(f.Mounts, FolderMount{Service: service, Target: target})
					e.Folders[key] = f
				}
			}
		}
		out = append(out, e)
	}
	slices.SortStableFunc(out, func(a, b Entry) int {
		return slices.Index(Categories, a.Category) - slices.Index(Categories, b.Category)
	})
	return out, nil
})

// Catalog is every app we offer.
func Catalog() ([]Entry, error) { return loadCatalog() }

// ErrNoEntry: not in the catalog.
var ErrNoEntry = errors.New("not in the catalog")

// Find an entry.
func Find(id string) (Entry, error) {
	all, err := Catalog()
	if err != nil {
		return Entry{}, err
	}
	if i := slices.IndexFunc(all, func(e Entry) bool { return e.ID == id }); i >= 0 {
		return all[i], nil
	}
	return Entry{}, ErrNoEntry
}

// noFolder: an optional folder that was not chosen; its mount is left out.
const noFolder = "-"

// Make an app of the entry. Folders by their key; people is the group of the
// people who use the shares.
func (e Entry) Make(folders map[string]string, people int) (Composed, error) {
	doc, err := composeDoc(e.compose)
	if err != nil {
		return Composed{}, err
	}
	c := &composer{values: map[string]string{"people": strconv.Itoa(people)}, secret: password, made: map[string]string{}}
	c.pick = func(key string) string {
		if p := folders[key]; p != "" {
			return p
		}
		if !e.Folders[key].Optional {
			c.problem("folders."+key, "folder_missing", "", true)
		}
		return noFolder
	}
	c.file(doc)
	c.out.App.Catalog = e.ID
	c.out.App.Web = &Web{Port: e.Web.Port, Path: e.Web.Path}
	return c.out, nil
}

// Choose the port of the page and the memory of the container behind it, 0:
// as the entry says. A port that is taken still becomes the next free one.
func (a *App) Choose(port int, memory int64) {
	if a.Web == nil {
		return
	}
	for i := range a.Services {
		s := &a.Services[i]
		j := slices.IndexFunc(s.Ports, func(p Port) bool { return p.Host == a.Web.Port && p.Protocol() == "tcp" })
		if j < 0 {
			continue
		}
		s.Memory = memory
		if port != 0 {
			s.Ports[j].Host, a.Web.Port = port, port
			a.follow()
		}
		return
	}
}

// password of 32 letters and digits: what every database and address takes.
func password() string { return rand.Text() + rand.Text()[:6] }
