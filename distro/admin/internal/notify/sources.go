// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// FromMdadm turns an event of `mdadm --monitor` (its PROGRAM gets the
// event, the array and maybe a member) into a notice, or a key to resolve.
// ok is false for events that tell nothing to the owner.
func FromMdadm(event, array, member string) (n Notice, resolve string, ok bool) {
	name := filepath.Base(array)
	params := map[string]string{"array": name}
	if member != "" {
		params["disk"] = member
	}
	key := "raid:" + name
	switch event {
	case "Fail", "FailSpare":
		return Notice{Key: key, Code: CodeRAIDFailed, Level: Critical, Params: params}, "", true
	// Not SparesMissing: pools have no spare disks. It comes on every boot when
	// mdadm.conf says spares=1, as it did for arrays recorded during their
	// first sync, and the healthy pool was called degraded for good (BUG-360).
	case "DegradedArray":
		return Notice{Key: key, Code: CodeRAIDDegraded, Level: Critical, Params: params}, "", true
	case "RebuildFinished", "SpareActive":
		return Notice{Key: key + ":rebuilt", Code: CodeRAIDRebuilt, Level: Info, Params: params}, key, true
	}
	return Notice{}, "", false
}

// FromSmartd turns smartd's warning (`-M exec`, its SMARTD_* environment)
// into a notice.
func FromSmartd(env func(string) string) (Notice, bool) {
	dev := env("SMARTD_DEVICE")
	if dev == "" {
		return Notice{}, false
	}
	params := map[string]string{"disk": dev, "message": env("SMARTD_MESSAGE"), "info": env("SMARTD_DEVICEINFO")}
	level := Warning
	switch env("SMARTD_FAILTYPE") {
	case "Health", "FailedHealthCheck", "FailedOpenDevice":
		level = Critical
	case "EmailTest":
		return Notice{}, false
	}
	return Notice{Key: "smart:" + dev + ":" + env("SMARTD_FAILTYPE"), Code: CodeSMART, Level: level, Params: params}, true
}

// Space thresholds: warn at 85 %, critical at 95 % (research 05 §3.3).
const (
	SpaceWarn     = 0.85
	SpaceCritical = 0.95
)

// FromSpace is the notice for a filesystem at path used to fraction
// used, or the key to resolve when it has room again.
func FromSpace(path string, used float64, free uint64) (n Notice, resolve string, ok bool) {
	key := "space:" + path
	params := map[string]string{"path": path, "percent": fmt.Sprintf("%.0f", used*100), "free": humanBytes(free), "free_bytes": strconv.FormatUint(free, 10)}
	switch {
	case used >= SpaceCritical:
		return Notice{Key: key, Code: CodeSpaceFull, Level: Critical, Params: params}, "", true
	case used >= SpaceWarn:
		return Notice{Key: key, Code: CodeSpaceLow, Level: Warning, Params: params}, "", true
	}
	return Notice{}, key, true
}

func humanBytes(n uint64) string {
	const unit = 1000
	if n < unit {
		return fmt.Sprintf("%d B", n)
	}
	div, exp := uint64(unit), 0
	for m := n / unit; m >= unit; m /= unit {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f %cB", float64(n)/float64(div), "kMGTPE"[exp])
}

var texts = map[string]map[string][2]string{
	"ru": {
		CodeRAIDFailed:   {"Отказал диск пула {array}", "Диск {disk} выбыл из массива {array}. Файлы целы, но запаса больше нет: замените диск."},
		CodeRAIDDegraded: {"Пул {array} без запаса", "В массиве {array} не хватает диска. Файлы целы, но следующий отказ их погубит: замените диск."},
		CodeRAIDRebuilt:  {"Пул {array} восстановлен", "Массив {array} снова с полным запасом."},
		CodeSMART:        {"Диск {disk} сообщает о проблеме", "{message}"},
		CodeSpaceLow:     {"Место заканчивается: {path}", "Занято {percent} %, свободно {free}."},
		CodeSpaceFull:    {"Места почти нет: {path}", "Занято {percent} %, свободно {free}. Запись скоро остановится."},
		CodeScrubErrors:  {"Проверка пула {pool} нашла ошибки", "Ошибок: {errors}. Подробности — в журнале alpha-scrub."},
	},
	"uk": {
		CodeRAIDFailed:   {"Відмовив диск пулу {array}", "Диск {disk} вибув із масиву {array}. Файли цілі, але запасу більше немає: замініть диск."},
		CodeRAIDDegraded: {"Пул {array} без запасу", "У масиві {array} бракує диска. Файли цілі, але наступна відмова їх згубить: замініть диск."},
		CodeRAIDRebuilt:  {"Пул {array} відновлено", "Масив {array} знову з повним запасом."},
		CodeSMART:        {"Диск {disk} повідомляє про проблему", "{message}"},
		CodeSpaceLow:     {"Місце закінчується: {path}", "Зайнято {percent} %, вільно {free}."},
		CodeSpaceFull:    {"Місця майже немає: {path}", "Зайнято {percent} %, вільно {free}. Запис скоро зупиниться."},
		CodeScrubErrors:  {"Перевірка пулу {pool} знайшла помилки", "Помилок: {errors}. Подробиці — в журналі alpha-scrub."},
	},
	"en": {
		CodeRAIDFailed:   {"A disk of pool {array} failed", "Disk {disk} dropped out of array {array}. Files are safe, but there is no spare left: replace the disk."},
		CodeRAIDDegraded: {"Pool {array} has no spare", "Array {array} is missing a disk. Files are safe, but the next failure loses them: replace the disk."},
		CodeRAIDRebuilt:  {"Pool {array} is whole again", "Array {array} has its full redundancy again."},
		CodeSMART:        {"Disk {disk} reports a problem", "{message}"},
		CodeSpaceLow:     {"Running out of space: {path}", "{percent} % used, {free} free."},
		CodeSpaceFull:    {"Almost no space: {path}", "{percent} % used, {free} free. Writing will stop soon."},
		CodeScrubErrors:  {"The check of pool {pool} found errors", "Errors: {errors}. Details in the alpha-scrub log."},
	},
}

// Text is the title and body of n in lang (ru, uk, en; en otherwise).
func Text(n Notice, lang string) (title, body string) {
	t, ok := texts[lang]
	if !ok {
		t = texts["en"]
	}
	pair, ok := t[n.Code]
	if !ok {
		return n.Code, ""
	}
	fill := func(s string) string {
		for k, v := range n.Params {
			s = strings.ReplaceAll(s, "{"+k+"}", v)
		}
		return s
	}
	return fill(pair[0]), fill(pair[1])
}

// SendNtfy posts n to an ntfy topic URL (https://ntfy.sh/<topic> or one's
// own server), worded in lang.
func SendNtfy(ctx context.Context, url string, n Notice, lang string) error {
	title, body := Text(n, lang)
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewBufferString(body))
	if err != nil {
		return err
	}
	req.Header.Set("Title", title)
	prio := map[string]string{Critical: "urgent", Warning: "high", Info: "default"}[n.Level]
	req.Header.Set("Priority", prio)
	req.Header.Set("Tags", "kinolune,"+n.Level)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("ntfy: %s", resp.Status)
	}
	return nil
}
