// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"context"
	"encoding/json"
	"log/slog"
	"os"
)

// Raise records n in the store. kinolune-notify.path sees that and sends it out
// (DIST-073): whoever raises a notice may have no network, or no time to wait.
func Raise(_ context.Context, store *Store, n Notice, log *slog.Logger) error {
	got, _, err := store.Add(n)
	if err != nil {
		return err
	}
	title, _ := Text(got, "en")
	log.Info("notice", "code", got.Code, "level", got.Level, "key", got.Key, "count", got.Count, "title", title)
	return nil
}

// Language of the installation (install.json), for what goes out.
func Language() string {
	var inst struct {
		Language string `json:"language"`
	}
	if data, err := os.ReadFile("/var/lib/alpha/install.json"); err == nil {
		_ = json.Unmarshal(data, &inst)
	}
	if inst.Language == "" {
		return "en"
	}
	return inst.Language
}
