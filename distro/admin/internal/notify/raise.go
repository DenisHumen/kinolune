// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"context"
	"encoding/json"
	"log/slog"
	"os"
)

// Raise records n in the store and sends it to ntfy when it is new or worse
// and /etc/alpha/notify.json has {"ntfy_url": "https://ntfy.sh/<topic>"}.
func Raise(ctx context.Context, store *Store, n Notice, log *slog.Logger) error {
	got, fresh, err := store.Add(n)
	if err != nil {
		return err
	}
	title, _ := Text(got, "en")
	log.Info("notice", "code", got.Code, "level", got.Level, "key", got.Key, "count", got.Count, "title", title)
	if !fresh {
		return nil
	}
	var cfg struct {
		NtfyURL string `json:"ntfy_url"`
	}
	if data, err := os.ReadFile("/etc/alpha/notify.json"); err == nil {
		_ = json.Unmarshal(data, &cfg)
	}
	if cfg.NtfyURL != "" {
		if err := SendNtfy(ctx, cfg.NtfyURL, got, language()); err != nil {
			log.Warn("ntfy", "err", err)
		}
	}
	return nil
}

// language of the installation (install.json), for ntfy.
func language() string {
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
