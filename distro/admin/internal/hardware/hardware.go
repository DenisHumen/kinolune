// SPDX-License-Identifier: MPL-2.0

// Package hardware says what this computer is made of, for the file for
// whoever helps (DIST-080): models, numbers of devices and their drivers.
// Serial numbers and addresses are never read.
package hardware

import (
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// Report is the computer as the kernel sees it.
type Report struct {
	// Computer, Board and Firmware are what the maker has written there.
	Computer string `json:"computer,omitempty"`
	Board    string `json:"board,omitempty"`
	Firmware string `json:"firmware,omitempty"`
	CPU      string `json:"cpu,omitempty"`
	Threads  int    `json:"threads,omitempty"`
	MemoryMB uint64 `json:"memory_mb,omitempty"`
	UEFI     bool   `json:"uefi"`
	TPM      bool   `json:"tpm"`
	// Devices on the PCI bus but for bridges; Driver "" is one that nothing drives.
	Devices []Device `json:"devices"`
	Network []Port   `json:"network"`
	Disks   []Disk   `json:"disks"`
	// Video are the drivers of the chips that can convert films.
	Video []string `json:"video"`
}

// Device is a PCI device: class and maker:model as in the PCI list.
type Device struct {
	Class  string `json:"class"`
	ID     string `json:"id"`
	Driver string `json:"driver,omitempty"`
}

// Port is a network card.
type Port struct {
	Driver   string `json:"driver"`
	Wireless bool   `json:"wireless,omitempty"`
	State    string `json:"state,omitempty"`
	Mbit     int    `json:"mbit,omitempty"`
}

// Disk is a disk that belongs to the computer or is plugged into it.
type Disk struct {
	Name       string `json:"name"`
	Model      string `json:"model,omitempty"`
	SizeGB     uint64 `json:"size_gb"`
	Bus        string `json:"bus,omitempty"`
	Rotational bool   `json:"rotational,omitempty"`
}

// Read looks below root ("/" on a real computer). What is not there is left out.
func Read(root string) Report {
	at := func(p string) string { return filepath.Join(root, p) }
	dmi := func(names ...string) string {
		var out []string
		for _, n := range names {
			if v := line(at("sys/class/dmi/id/" + n)); v != "" && !strings.Contains(strings.ToLower(v), "filled by") && !slices.Contains(out, v) {
				out = append(out, v)
			}
		}
		return strings.Join(out, " ")
	}
	r := Report{
		Computer: dmi("sys_vendor", "product_name"),
		Board:    dmi("board_vendor", "board_name"),
		Firmware: dmi("bios_vendor", "bios_version", "bios_date"),
		UEFI:     exists(at("sys/firmware/efi")),
		TPM:      exists(at("sys/class/tpm/tpm0")),
		Devices:  []Device{}, Network: []Port{}, Disks: []Disk{}, Video: []string{},
	}
	for _, l := range lines(at("proc/cpuinfo")) {
		k, v, _ := strings.Cut(l, ":")
		switch strings.TrimSpace(k) {
		case "processor":
			r.Threads++
		case "model name":
			r.CPU = strings.TrimSpace(v)
		}
	}
	for _, l := range lines(at("proc/meminfo")) {
		if f := strings.Fields(l); len(f) > 1 && f[0] == "MemTotal:" {
			kb, _ := strconv.ParseUint(f[1], 10, 64)
			r.MemoryMB = kb / 1024
		}
	}
	for _, d := range list(at("sys/bus/pci/devices")) {
		class := strings.TrimPrefix(line(filepath.Join(d, "class")), "0x")
		if len(class) < 4 || strings.HasPrefix(class, "06") { // bridges
			continue
		}
		r.Devices = append(r.Devices, Device{Class: class[:4],
			ID:     strings.TrimPrefix(line(filepath.Join(d, "vendor")), "0x") + ":" + strings.TrimPrefix(line(filepath.Join(d, "device")), "0x"),
			Driver: driver(d)})
	}
	for _, d := range list(at("sys/class/net")) {
		dev := filepath.Join(d, "device")
		if !exists(dev) { // made by software: bridges, loopback
			continue
		}
		p := Port{Driver: driver(dev), Wireless: exists(filepath.Join(d, "wireless")) || exists(filepath.Join(d, "phy80211")), State: line(filepath.Join(d, "operstate"))}
		// -1 without a cable, and an error for some cards.
		if n, err := strconv.Atoi(line(filepath.Join(d, "speed"))); err == nil && n > 0 {
			p.Mbit = n
		}
		r.Network = append(r.Network, p)
	}
	for _, d := range list(at("sys/block")) {
		if !exists(filepath.Join(d, "device")) {
			continue
		}
		sectors, _ := strconv.ParseUint(line(filepath.Join(d, "size")), 10, 64)
		if sectors == 0 {
			continue
		}
		r.Disks = append(r.Disks, Disk{Name: filepath.Base(d), Model: line(filepath.Join(d, "device/model")),
			SizeGB: sectors * 512 / 1e9, Bus: bus(d), Rotational: line(filepath.Join(d, "queue/rotational")) == "1"})
	}
	for _, d := range list(at("sys/class/drm")) {
		if strings.HasPrefix(filepath.Base(d), "renderD") {
			r.Video = append(r.Video, driver(filepath.Join(d, "device")))
		}
	}
	return r
}

// bus is where the disk hangs: the path of its device names it.
func bus(dir string) string {
	p, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return ""
	}
	for _, b := range []struct{ part, name string }{{"/usb", "usb"}, {"/nvme", "nvme"}, {"/mmc", "mmc"}, {"/ata", "sata"}, {"/virtio", "virtio"}} {
		if strings.Contains(p, b.part) {
			return b.name
		}
	}
	return ""
}

func driver(dir string) string {
	p, err := os.Readlink(filepath.Join(dir, "driver"))
	if err != nil {
		return ""
	}
	return filepath.Base(p)
}

func exists(p string) bool { _, err := os.Stat(p); return err == nil }

func list(dir string) []string {
	es, _ := os.ReadDir(dir)
	out := make([]string, 0, len(es))
	for _, e := range es {
		out = append(out, filepath.Join(dir, e.Name()))
	}
	return out
}

func line(p string) string {
	b, _ := os.ReadFile(p)
	return strings.Join(strings.Fields(string(b)), " ")
}

func lines(p string) []string {
	b, _ := os.ReadFile(p)
	return strings.Split(string(b), "\n")
}
