// SPDX-License-Identifier: MPL-2.0

package answers

import (
	"fmt"
	"regexp"
	"strings"
	"time"
	_ "time/tzdata" // the live system need not have the zones
)

// The editions of Kinolune OS (ADR-0178). An installation medium carries one
// of them (distro/scripts/build-iso.sh); an answer file may name it.
const (
	EditionServer  = "server"
	EditionDesktop = "desktop"
)

// What opens when a Desktop computer starts (kinolune-session).
const (
	StartTV      = "tv"
	StartDesktop = "desktop"
)

// DesktopImageRepo is where the Desktop images are published.
const DesktopImageRepo = DefaultImageRepo + "-desktop"

// DesktopHostname differs from DefaultHostname on purpose: with both editions
// in one home kinolune.local stays the server.
const DesktopHostname = "kinolune-tv"

// Desktop: whether this is the Desktop edition.
func (a *Answers) Desktop() bool { return a.Edition == EditionDesktop }

// ImageRepo is the registry an edition is updated from.
func ImageRepo(edition string) string {
	if edition == EditionDesktop {
		return DesktopImageRepo
	}
	return DefaultImageRepo
}

// HostnameOf is the host name an edition gets when nobody names it.
func HostnameOf(edition string) string {
	if edition == EditionDesktop {
		return DesktopHostname
	}
	return DefaultHostname
}

// SetEdition makes a an answer file of the edition on the medium ("" is
// Server). An answer file of the other edition is an error: its system is not
// on this medium.
func (a *Answers) SetEdition(medium string) error {
	if medium == "" {
		medium = EditionServer
	}
	if a.Edition == "" {
		a.Edition = medium
	}
	if a.Edition != medium {
		return fmt.Errorf("edition: the answer file is for %q, this installer has %q", a.Edition, medium)
	}
	return nil
}

// Keyboards are the layouts the installer offers, as XKB names. English comes
// first everywhere: the password was typed in it in the installer.
var Keyboards = []string{"us", "us,ua", "us,ru", "us,ua,ru", "us,de", "us,pl", "us,fr", "us,es", "us,it"}

// KeyboardOf is the suggestion for a language of the installer (uk, uk_UA).
func KeyboardOf(lang string) string {
	lang, _, _ = strings.Cut(lang, "_")
	switch lang {
	case "uk":
		return "us,ua"
	case "ru":
		return "us,ru"
	}
	return "us"
}

// Timezones are the zones the screens offer, from west to east; an answer file
// and the page may have any other.
var Timezones = []string{
	"Pacific/Honolulu", "America/Anchorage", "America/Los_Angeles", "America/Denver", "America/Chicago",
	"America/New_York", "America/Halifax", "America/Sao_Paulo", "Atlantic/Azores", "UTC", "Europe/London",
	"Europe/Lisbon", "Europe/Berlin", "Europe/Madrid", "Europe/Paris", "Europe/Prague", "Europe/Rome", "Europe/Warsaw",
	"Europe/Athens", "Europe/Bucharest", "Europe/Chisinau", "Europe/Helsinki", "Europe/Kyiv", "Europe/Riga",
	"Europe/Tallinn", "Europe/Vilnius", "Asia/Jerusalem", "Africa/Cairo", "Europe/Istanbul", "Europe/Minsk", "Europe/Moscow",
	"Asia/Baku", "Asia/Dubai", "Asia/Tbilisi", "Asia/Yerevan", "Asia/Tashkent", "Asia/Almaty", "Asia/Kolkata",
	"Asia/Bangkok", "Asia/Singapore", "Asia/Shanghai", "Asia/Tokyo", "Asia/Seoul", "Australia/Sydney", "Pacific/Auckland",
}

// OldTimezones: names that browsers still give a zone (Chrome says
// Europe/Kiev), and the one it has now.
var OldTimezones = map[string]string{
	"Europe/Kiev": "Europe/Kyiv", "Asia/Calcutta": "Asia/Kolkata", "Etc/UTC": "UTC",
}

// TimezoneOf is the suggestion for a language of the installer (uk, uk_UA).
func TimezoneOf(lang string) string {
	lang, _, _ = strings.Cut(lang, "_")
	if lang == "uk" || lang == "ru" {
		return "Europe/Kyiv"
	}
	return "UTC"
}

// Locale is the system locale of a language: uk -> uk_UA.UTF-8.
func Locale(lang string) string {
	l, region, _ := strings.Cut(lang, "_")
	if region == "" {
		region = map[string]string{"en": "US", "uk": "UA", "ru": "RU"}[l]
	}
	if region == "" {
		return "C.UTF-8"
	}
	return l + "_" + region + ".UTF-8"
}

var (
	keyboardRe = regexp.MustCompile(`^[a-z]{2,8}(,[a-z]{2,8}){0,3}$`)
	timezoneRe = regexp.MustCompile(`^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+){0,2}$`)
)

// editionDefaults: after Language.
func (a *Answers) editionDefaults() {
	if a.Edition == "" {
		a.Edition = EditionServer
	}
	if !a.Desktop() {
		return
	}
	if a.Start == "" {
		a.Start = StartTV
	}
	if a.Keyboard == "" {
		a.Keyboard = KeyboardOf(a.Language)
	}
	if a.Timezone == "" {
		a.Timezone = TimezoneOf(a.Language)
	}
	if now, ok := OldTimezones[a.Timezone]; ok {
		a.Timezone = now
	}
}

func (a *Answers) checkEdition(bad func(string, ...any)) {
	for _, other := range []string{EditionServer, EditionDesktop} {
		if rest, ok := strings.CutPrefix(a.Image.Target, ImageRepo(other)); ok && other != a.Edition && (strings.HasPrefix(rest, ":") || strings.HasPrefix(rest, "@")) {
			bad("image.target: %s is the edition %q, the first update would replace the system with it", a.Image.Target, other)
		}
	}
	switch a.Edition {
	case EditionServer:
		if a.Start != "" || a.Keyboard != "" || a.Timezone != "" {
			bad("start, keyboard and timezone are only for edition %q", EditionDesktop)
		}
		return
	case EditionDesktop:
	default:
		bad("edition: %q or %q, got %q", EditionServer, EditionDesktop, a.Edition)
		return
	}
	if a.Disk.DataPartition {
		bad("disk.data_partition: only for edition %q, Desktop has the whole disk for one system", EditionServer)
	}
	if a.Start != StartTV && a.Start != StartDesktop {
		bad("start: %q or %q, got %q", StartTV, StartDesktop, a.Start)
	}
	if !keyboardRe.MatchString(a.Keyboard) {
		bad("keyboard: up to four XKB layouts, e.g. us,ua, got %q", a.Keyboard)
	}
	if _, err := time.LoadLocation(a.Timezone); err != nil || !timezoneRe.MatchString(a.Timezone) || a.Timezone == "Local" {
		bad("timezone: e.g. Europe/Kyiv, got %q", a.Timezone)
	}
}
