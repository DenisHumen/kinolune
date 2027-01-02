// SPDX-License-Identifier: MPL-2.0

package fakebus

import (
	"fmt"
	"slices"

	"github.com/godbus/dbus/v5"
)

// Fixture of the fake NetworkManager: wired connection active on enp1s0,
// a saved Wi-Fi profile, Wi-Fi radio on.
const (
	nmIface  = "org.freedesktop.NetworkManager"
	nmPath   = dbus.ObjectPath("/org/freedesktop/NetworkManager")
	devLo    = dbus.ObjectPath("/org/freedesktop/NetworkManager/Devices/1")
	devEth   = dbus.ObjectPath("/org/freedesktop/NetworkManager/Devices/2")
	devWifi  = dbus.ObjectPath("/org/freedesktop/NetworkManager/Devices/3")
	ip4Eth   = dbus.ObjectPath("/org/freedesktop/NetworkManager/IP4Config/2")
	connWire = dbus.ObjectPath("/org/freedesktop/NetworkManager/Settings/1")
	connWifi = dbus.ObjectPath("/org/freedesktop/NetworkManager/Settings/2")
	connLo   = dbus.ObjectPath("/org/freedesktop/NetworkManager/Settings/3")
	// The network of an app: a bridge and the cable of its container.
	devApp   = dbus.ObjectPath("/org/freedesktop/NetworkManager/Devices/8")
	devCable = dbus.ObjectPath("/org/freedesktop/NetworkManager/Devices/9")
	connApp  = dbus.ObjectPath("/org/freedesktop/NetworkManager/Settings/19")

	// WiredUUID and WifiUUID are the fixture connection UUIDs.
	WiredUUID = "5b1c3c1e-8f3e-4c39-9c8d-1f2a3b4c5d6e"
	WifiUUID  = "a7d2e0f4-2b6c-4e8a-9f1d-0c3b5a7e9d21"
)

type nmConn struct {
	path     dbus.ObjectPath
	uuid, id string
	typ      string
	device   dbus.ObjectPath
}

var nmConns = []nmConn{
	{connWire, WiredUUID, "Проводное подключение 1", "802-3-ethernet", devEth},
	{connWifi, WifiUUID, "HomeWiFi", "802-11-wireless", devWifi},
	{connLo, "4c0b0b5e-1d0c-4c3a-9a53-6f1f0a7f5b10", "lo", "loopback", devLo},
	{connApp, "4c0b0b5e-1d0c-4c3a-9a53-6f1f0a7f5b19", "kapp30dee108", "bridge", devApp},
}

// maxActive bounds activations per test (their objects are exported up front).
const maxActive = 32

func activePath(n int) dbus.ObjectPath {
	return dbus.ObjectPath(fmt.Sprintf("/org/freedesktop/NetworkManager/ActiveConnection/%d", n))
}

func (f *Fake) networkManager() error {
	steps := []struct {
		path  dbus.ObjectPath
		iface string
		props map[string]any
	}{
		{nmPath, nmIface, map[string]any{
			"Version": "1.54.0", "State": uint32(70), "Connectivity": uint32(4),
			"NetworkingEnabled": true, "WirelessEnabled": true, "WirelessHardwareEnabled": true,
			"Devices":           []dbus.ObjectPath{devLo, devEth, devWifi, devApp, devCable},
			"ActiveConnections": []dbus.ObjectPath{activePath(1)},
			"Checkpoints":       []dbus.ObjectPath{},
		}},
		{devLo, nmIface + ".Device", map[string]any{
			"Interface": "lo", "DeviceType": uint32(32), "State": uint32(100), "HwAddress": "00:00:00:00:00:00",
			"ActiveConnection": dbus.ObjectPath("/"), "Ip4Config": dbus.ObjectPath("/"), "Ip6Config": dbus.ObjectPath("/"),
		}},
		{devApp, nmIface + ".Device", map[string]any{
			"Interface": "kapp30dee108", "DeviceType": uint32(13), "State": uint32(100), "HwAddress": "7e:64:b7:1e:dc:7b",
			"ActiveConnection": dbus.ObjectPath("/"), "Ip4Config": dbus.ObjectPath("/"), "Ip6Config": dbus.ObjectPath("/"),
		}},
		{devCable, nmIface + ".Device", map[string]any{
			"Interface": "veth0", "DeviceType": uint32(20), "State": uint32(10), "HwAddress": "a6:51:ea:25:f4:f9",
			"ActiveConnection": dbus.ObjectPath("/"), "Ip4Config": dbus.ObjectPath("/"), "Ip6Config": dbus.ObjectPath("/"),
		}},
		{devEth, nmIface + ".Device", map[string]any{
			"Interface": "enp1s0", "DeviceType": uint32(1), "State": uint32(100), "HwAddress": "52:54:00:12:34:56",
			"ActiveConnection": activePath(1), "Ip4Config": ip4Eth, "Ip6Config": dbus.ObjectPath("/"),
		}},
		{devWifi, nmIface + ".Device", map[string]any{
			"Interface": "wlp2s0", "DeviceType": uint32(2), "State": uint32(30), "HwAddress": "52:54:00:ab:cd:ef",
			"ActiveConnection": dbus.ObjectPath("/"), "Ip4Config": dbus.ObjectPath("/"), "Ip6Config": dbus.ObjectPath("/"),
		}},
		{devWifi, nmIface + ".Device.Wireless", map[string]any{
			"AccessPoints": []dbus.ObjectPath{}, "ActiveAccessPoint": dbus.ObjectPath("/"), "LastScan": int64(1000),
		}},
		{ip4Eth, nmIface + ".IP4Config", map[string]any{
			"AddressData":    []map[string]dbus.Variant{{"address": dbus.MakeVariant("192.168.1.20"), "prefix": dbus.MakeVariant(uint32(24))}},
			"Gateway":        "192.168.1.1",
			"NameserverData": []map[string]dbus.Variant{{"address": dbus.MakeVariant("192.168.1.1")}},
		}},
	}
	for _, s := range steps {
		if err := f.object(s.path, s.iface, s.props); err != nil {
			return err
		}
	}
	for n := 1; n <= maxActive; n++ {
		if err := f.exportProps(activePath(n)); err != nil {
			return err
		}
	}
	if err := f.activate(1, nmConns[0]); err != nil {
		return err
	}
	for _, c := range nmConns {
		if err := f.profileObject(c); err != nil {
			return err
		}
	}
	for _, d := range []dbus.ObjectPath{devEth, devWifi} {
		if err := f.conn.ExportMethodTable(map[string]any{
			"Reapply": func(_ map[string]map[string]dbus.Variant, _ uint64, _ uint32) *dbus.Error {
				if err := f.record("Reapply", d); err != nil {
					return err
				}
				f.mu.Lock()
				defer f.mu.Unlock()
				f.applyLocked(d)
				return nil
			},
		}, d, nmIface+".Device"); err != nil {
			return err
		}
	}
	if err := f.conn.ExportMethodTable(map[string]any{
		"ListConnections": func() ([]dbus.ObjectPath, *dbus.Error) {
			f.mu.Lock()
			defer f.mu.Unlock()
			list := []dbus.ObjectPath{}
			for _, c := range []dbus.ObjectPath{connWire, connWifi, connLo, connApp, connNew} {
				if f.nm.mem[c] != nil {
					list = append(list, c)
				}
			}
			return list, nil
		},
		"GetConnectionByUuid": func(uuid string) (dbus.ObjectPath, *dbus.Error) {
			for _, c := range nmConns {
				if c.uuid == uuid {
					return c.path, nil
				}
			}
			return "", dbus.NewError("org.freedesktop.NetworkManager.Settings.InvalidConnection", []any{"No connection with the UUID was found."})
		},
	}, "/org/freedesktop/NetworkManager/Settings", nmIface+".Settings"); err != nil {
		return err
	}
	next := 2
	if err := f.wifi(); err != nil {
		return err
	}
	return f.conn.ExportMethodTable(map[string]any{
		"AddAndActivateConnection2":       f.joinWifi,
		"CheckpointAdjustRollbackTimeout": f.checkpointAdjust,
		"CheckConnectivity": func() (uint32, *dbus.Error) {
			v, _ := f.Prop(nmPath, nmIface, "Connectivity").(uint32)
			return v, nil
		},
		"CheckpointCreate":   f.checkpointCreate,
		"CheckpointDestroy":  f.checkpointDestroy,
		"CheckpointRollback": f.checkpointRollback,
		"ActivateConnection": func(conn, device, specific dbus.ObjectPath) (dbus.ObjectPath, *dbus.Error) {
			f.mu.Lock()
			full := next > maxActive
			f.mu.Unlock()
			if full {
				return "", dbus.MakeFailedError(fmt.Errorf("fake: too many activations"))
			}
			if err := f.record("ActivateConnection", conn); err != nil {
				return "", err
			}
			for _, c := range nmConns {
				if c.path == conn {
					f.mu.Lock()
					n := next
					next++
					f.mu.Unlock()
					if err := f.activate(n, c); err != nil {
						return "", dbus.MakeFailedError(err)
					}
					f.mu.Lock()
					f.applyLocked(c.device)
					f.mu.Unlock()
					return activePath(n), nil
				}
			}
			return "", dbus.NewError("org.freedesktop.NetworkManager.UnknownConnection", []any{"unknown"})
		},
		"DeactivateConnection": func(active dbus.ObjectPath) *dbus.Error {
			if err := f.record("DeactivateConnection", active); err != nil {
				return err
			}
			f.mu.Lock()
			list, _ := f.props[nmPath][nmIface]["ActiveConnections"].Value().([]dbus.ObjectPath)
			i := slices.Index(list, active)
			if i < 0 {
				f.mu.Unlock()
				return dbus.NewError("org.freedesktop.NetworkManager.ConnectionNotActive", []any{"not active"})
			}
			devs, _ := f.props[active][nmIface+".Connection.Active"]["Devices"].Value().([]dbus.ObjectPath)
			f.setLocked(nmPath, nmIface, "ActiveConnections", slices.Delete(slices.Clone(list), i, i+1))
			for _, d := range devs {
				f.setLocked(d, nmIface+".Device", "ActiveConnection", dbus.ObjectPath("/"))
				f.setLocked(d, nmIface+".Device", "State", uint32(30))
			}
			f.mu.Unlock()
			f.dropObject(active)
			return nil
		},
	}, nmPath, nmIface)
}

// activate creates active connection n for c and links it to its device.
func (f *Fake) activate(n int, c nmConn) error {
	ap := activePath(n)
	if err := f.object(ap, nmIface+".Connection.Active", map[string]any{
		"Id": c.id, "Uuid": c.uuid, "Type": c.typ, "Devices": []dbus.ObjectPath{c.device}, "State": uint32(2),
		"Connection": c.path,
	}); err != nil {
		return err
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	list, _ := f.props[nmPath][nmIface]["ActiveConnections"].Value().([]dbus.ObjectPath)
	if !slices.Contains(list, ap) {
		f.setLocked(nmPath, nmIface, "ActiveConnections", append(slices.Clone(list), ap))
	}
	f.setLocked(c.device, nmIface+".Device", "ActiveConnection", ap)
	f.setLocked(c.device, nmIface+".Device", "State", uint32(100))
	return nil
}
