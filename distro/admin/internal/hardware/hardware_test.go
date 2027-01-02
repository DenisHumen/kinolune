// SPDX-License-Identifier: MPL-2.0

package hardware

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// miniPC is a computer with one disk, a cable and a Wi-Fi card nothing drives.
func miniPC(t *testing.T) string {
	root := t.TempDir()
	for p, v := range map[string]string{
		"sys/class/dmi/id/sys_vendor":                            "Maker\n",
		"sys/class/dmi/id/product_name":                          "Mini N100\n",
		"sys/class/dmi/id/board_name":                            "To be filled by O.E.M.\n",
		"sys/class/dmi/id/product_serial":                        "SECRET-SERIAL\n",
		"sys/class/dmi/id/bios_version":                          "1.07\n",
		"sys/firmware/efi/fw_platform_size":                      "64\n",
		"proc/cpuinfo":                                           "processor\t: 0\nmodel name\t: Intel(R) N100\nprocessor\t: 1\nmodel name\t: Intel(R) N100\n",
		"proc/meminfo":                                           "MemTotal:       16142336 kB\nMemFree: 1 kB\n",
		"sys/devices/pci/00/class":                               "0x030000\n",
		"sys/devices/pci/00/vendor":                              "0x8086\n",
		"sys/devices/pci/00/device":                              "0x46d1\n",
		"sys/devices/pci/01/class":                               "0x020000\n",
		"sys/devices/pci/01/vendor":                              "0x8086\n",
		"sys/devices/pci/01/device":                              "0x125c\n",
		"sys/devices/pci/01/net/enp1s0/address":                  "52:54:00:12:34:56\n",
		"sys/devices/pci/01/net/enp1s0/speed":                    "2500\n",
		"sys/devices/pci/01/net/enp1s0/operstate":                "up\n",
		"sys/devices/pci/02/class":                               "0x028000\n",
		"sys/devices/pci/02/vendor":                              "0x14c3\n",
		"sys/devices/pci/02/device":                              "0x7902\n",
		"sys/devices/pci/03/class":                               "0x060400\n",
		"sys/devices/pci/04/nvme/nvme0/nvme0n1/size":             "1000215216\n",
		"sys/devices/pci/04/nvme/nvme0/model":                    "Some SSD   512GB  \n",
		"sys/devices/pci/04/nvme/nvme0/serial":                   "SECRET-DISK\n",
		"sys/devices/virtual/net/lo/operstate":                   "unknown\n",
		"sys/drivers/i915/x":                                     "",
		"sys/drivers/igc/x":                                      "",
		"sys/devices/pci/00/drm/renderD128/dev":                  "226:128\n",
		"sys/devices/pci/04/nvme/nvme0/nvme0n1/queue/rotational": "0\n",
	} {
		p = filepath.Join(root, p)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(v), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for from, to := range map[string]string{
		"sys/bus/pci/devices/0000:00:02.0":             "sys/devices/pci/00",
		"sys/bus/pci/devices/0000:01:00.0":             "sys/devices/pci/01",
		"sys/bus/pci/devices/0000:02:00.0":             "sys/devices/pci/02",
		"sys/bus/pci/devices/0000:03:00.0":             "sys/devices/pci/03",
		"sys/devices/pci/00/driver":                    "sys/drivers/i915",
		"sys/devices/pci/01/driver":                    "sys/drivers/igc",
		"sys/class/net/enp1s0":                         "sys/devices/pci/01/net/enp1s0",
		"sys/class/net/lo":                             "sys/devices/virtual/net/lo",
		"sys/devices/pci/01/net/enp1s0/device":         "sys/devices/pci/01",
		"sys/block/nvme0n1":                            "sys/devices/pci/04/nvme/nvme0/nvme0n1",
		"sys/devices/pci/04/nvme/nvme0/nvme0n1/device": "sys/devices/pci/04/nvme/nvme0",
		"sys/class/drm/renderD128":                     "sys/devices/pci/00/drm/renderD128",
		"sys/devices/pci/00/drm/renderD128/device":     "sys/devices/pci/00",
	} {
		from = filepath.Join(root, from)
		if err := os.MkdirAll(filepath.Dir(from), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(filepath.Join(root, to), from); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

func TestRead(t *testing.T) {
	b, err := json.Marshal(Read(miniPC(t)))
	if err != nil {
		t.Fatal(err)
	}
	want := `{"computer":"Maker Mini N100","firmware":"1.07","cpu":"Intel(R) N100","threads":2,"memory_mb":15764,"uefi":true,"tpm":false,` +
		`"devices":[{"class":"0300","id":"8086:46d1","driver":"i915"},{"class":"0200","id":"8086:125c","driver":"igc"},{"class":"0280","id":"14c3:7902"}],` +
		`"network":[{"driver":"igc","state":"up","mbit":2500}],` +
		`"disks":[{"name":"nvme0n1","model":"Some SSD 512GB","size_gb":512,"bus":"nvme"}],"video":["i915"]}`
	if string(b) != want {
		t.Errorf("got  %s\nwant %s", b, want)
	}
	if strings.Contains(string(b), "SECRET") || strings.Contains(string(b), "52:54") {
		t.Error("something that names one computer is in the report")
	}
}

// Nothing to read is no reason to fail.
func TestReadNothing(t *testing.T) {
	if r := Read(t.TempDir()); r.CPU != "" || r.Devices == nil || r.Disks == nil {
		t.Errorf("%+v", r)
	}
}
