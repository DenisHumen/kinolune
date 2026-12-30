// SPDX-License-Identifier: MPL-2.0

package fake

const tb = 1000_000_000_000

type obj = map[string]any

// Home makes the server the one of the design (docs/design/console-tui-spec.md):
// a storage without its second disk, a worn disk and two free ones. Only
// fields of the recorded answers are used.
func (s *Server) Home() *Server {
	s.Edit("info", func(d map[string]any) { d["os_version"] = "0.1.0-alpha.1+45.20261201.1" })
	s.Edit("system", func(d map[string]any) {
		d["os_version"], d["cpus"], d["uptime_seconds"] = "0.1.0-alpha.1+45.20261201.1", 4, 3*86400+4*3600
	})
	s.Edit("history", func(d map[string]any) { d["points"] = []any{obj{"cpu": 0.25}} })
	drive := func(dev, vendor, model, serial string, size float64, rpm int, health obj, blocks ...any) obj {
		return obj{"id": vendor + "-" + serial, "vendor": vendor, "model": model, "serial": serial, "size": size, "rotation_rpm": rpm,
			"devices": []any{"/dev/" + dev}, "health": health, "blocks": append([]any{obj{"device": "/dev/" + dev, "size": size}}, blocks...)}
	}
	s.Edit("notices", func(d map[string]any) {
		for _, x := range d["notices"].([]any) {
			if p := x.(map[string]any)["params"].(map[string]any); p["disk"] != nil {
				p["disk"] = "sdc"
			}
		}
	})
	block := func(dev, fs, label, uuid string) obj {
		return obj{"device": "/dev/" + dev, "fs_type": fs, "label": label, "uuid": uuid, "usage": "filesystem"}
	}
	old := block("sdc1", "btrfs", "archive", "old")
	old["mountable"] = true
	usb := block("sdf1", "exfat", "USB", "usb")
	usb["unmountable"], usb["mount_points"] = true, []any{"/run/media/alpha-admin/USB"}
	nvme := drive("nvme0n1", "", "Samsung SSD 980 500GB", "S1XXXX", 500107862016, 0, obj{"status": "ok", "temperature_c": 38, "power_on_hours": 4211})
	nvme["system"] = true
	s.Edit("disks", func(d map[string]any) {
		d["drives"] = []any{
			nvme,
			drive("sdb", "WDC", "WD40EFRX", "WD-B1234", 4*tb, 5400, obj{"status": "ok", "temperature_c": 35, "power_on_hours": 9000}, block("sdb1", "btrfs", "media", "pool-media")),
			drive("sdc", "WDC", "WD40EFRX", "WD-C5678", 4*tb, 5400, obj{"status": "warning", "temperature_c": 41, "power_on_hours": 36000,
				"bad_sectors": 8, "problems": []any{"bad-sectors"}}, old),
			drive("sdd", "WDC", "WD40EFRX", "WD-D9012", 4*tb, 5400, obj{"status": "ok", "temperature_c": 33, "power_on_hours": 12}),
			drive("sde", "Seagate", "ST8000VN004", "ZA-E3456", 8*tb, 7200, obj{"status": "unknown"}),
			drive("sdf", "SanDisk", "Ultra", "U1XXXX", 64023257088, 0, obj{"status": "failing", "problems": []any{"smart-failing"}}, usb),
		}
	})
	s.Edit("storage", func(d map[string]any) {
		free := func(id, dev, model string, size float64, data bool, health obj) obj {
			return obj{"id": id, "device": "/dev/" + dev, "model": model, "size": size, "has_data": data, "health": health}
		}
		d["disks"] = []any{free("WDC-WD-C5678", "sdc", "WD40EFRX", 4*tb, true, obj{"status": "warning", "bad_sectors": 8, "problems": []any{"bad-sectors"}}),
			free("WDC-WD-D9012", "sdd", "WD40EFRX", 4*tb, false, obj{"status": "ok"}),
			free("Seagate-ZA-E3456", "sde", "ST8000VN004", 8*tb, false, obj{"status": "unknown"})}
		p := d["pools"].([]any)[0].(map[string]any)
		p["uuid"], p["mounted"], p["size"], p["free"] = "pool-media", true, 4*tb, 1.2*tb
	})
	return s
}

// Healthy takes away everything that needs attention.
func (s *Server) Healthy() *Server {
	s.Home()
	s.Edit("disks", func(d map[string]any) { l := d["drives"].([]any); d["drives"] = []any{l[0], l[1], l[3]} })
	s.Edit("storage", func(d map[string]any) {
		h := d["pools"].([]any)[0].(map[string]any)["health"].(map[string]any)
		h["state"], h["members"] = "ok", []any{obj{"device": "/dev/sdb1", "devid": 1, "state": "ok"}}
	})
	s.Edit("notices", func(d map[string]any) { d["notices"] = []any{} })
	s.Edit("update", func(d map[string]any) {
		u := d["update"].(map[string]any)
		u["state"], u["available"], u["rollout"] = "up-to-date", nil, nil
	})
	s.Edit("services", func(d map[string]any) {
		for _, x := range d["services"].([]any) {
			if v := x.(map[string]any); v["active_state"] == "failed" {
				v["active_state"], v["result"] = "active", "success"
			}
		}
	})
	return s
}
