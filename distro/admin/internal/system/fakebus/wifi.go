// SPDX-License-Identifier: MPL-2.0

package fakebus

import (
	"fmt"
	"time"

	"github.com/godbus/dbus/v5"
)

// The Wi-Fi part of the fake NetworkManager. HomeWiFi is a known network,
// «Дача» is open, Work wants a company's log-in; the password of every
// network is WifiPassword.
const (
	connNew = dbus.ObjectPath("/org/freedesktop/NetworkManager/Settings/9")
	ip4Wifi = dbus.ObjectPath("/org/freedesktop/NetworkManager/IP4Config/3")
	apBase  = "/org/freedesktop/NetworkManager/AccessPoint/"

	// WifiPassword opens every network of the fake.
	WifiPassword = "correct horse"
	// NewWifiUUID is the profile of a network that was joined.
	NewWifiUUID = "0e9a7f35-54c1-4a0b-8c53-9a51c6b2c001"
)

// Station is an access point.
type Station struct {
	SSID       string
	Strength   byte
	MHz        uint32
	Flags, RSN uint32
}

var stations = []Station{
	{"HomeWiFi", 60, 2437, 1, 0x188},
	{"HomeWiFi", 80, 5180, 1, 0x588},
	{"Дача", 40, 2412, 0, 0},
	{"Work", 90, 5500, 1, 0x288},
	{"", 99, 2412, 1, 0x188},
	{"New6", 70, 6135, 1, 0x408},
	{"Silent", 30, 2412, 1, 0x188}, // no address in it
}

func apPath(i int) dbus.ObjectPath { return dbus.ObjectPath(fmt.Sprint(apBase, i+1)) }

func objectOf(v dbus.Variant) dbus.ObjectPath {
	p, _ := v.Value().(dbus.ObjectPath)
	return p
}

func (f *Fake) wifi() error {
	for i, s := range stations {
		if err := f.object(apPath(i), nmIface+".AccessPoint", map[string]any{
			"Ssid": []byte(s.SSID), "Strength": s.Strength, "Frequency": s.MHz, "Flags": s.Flags, "WpaFlags": uint32(0), "RsnFlags": s.RSN,
		}); err != nil {
			return err
		}
	}
	if err := f.object(ip4Wifi, nmIface+".IP4Config", map[string]any{
		"AddressData": []map[string]dbus.Variant{{"address": dbus.MakeVariant("192.168.7.50"), "prefix": dbus.MakeVariant(uint32(24))}},
		"Gateway":     "192.168.7.1",
	}); err != nil {
		return err
	}
	for _, c := range []dbus.ObjectPath{connWifi, connNew} {
		if err := f.conn.ExportMethodTable(map[string]any{
			"Delete": func() *dbus.Error {
				if err := f.record("Delete", c); err != nil {
					return err
				}
				f.mu.Lock()
				defer f.mu.Unlock()
				delete(f.nm.mem, c)
				delete(f.nm.disk, c)
				return nil
			},
			"Save": func() *dbus.Error {
				if err := f.record("Save", c); err != nil {
					return err
				}
				f.mu.Lock()
				defer f.mu.Unlock()
				f.nm.disk[c] = copyOf(f.nm.mem[c])
				return nil
			},
			"GetSettings": func() (map[string]map[string]dbus.Variant, *dbus.Error) {
				f.mu.Lock()
				defer f.mu.Unlock()
				if f.nm.mem[c] == nil {
					return nil, dbus.NewError("org.freedesktop.DBus.Error.UnknownObject", nil)
				}
				s := copyOf(f.nm.mem[c])
				delete(s, "802-11-wireless-security") // secrets are not told
				return s, nil
			},
		}, c, nmIface+".Settings.Connection"); err != nil {
			return err
		}
	}
	return f.conn.ExportMethodTable(map[string]any{
		"RequestScan": func(map[string]dbus.Variant) *dbus.Error {
			if err := f.record("RequestScan"); err != nil {
				return err
			}
			time.AfterFunc(50*time.Millisecond, func() {
				list := []dbus.ObjectPath{}
				for i := range stations {
					list = append(list, apPath(i))
				}
				f.SetProp(devWifi, nmIface+".Device.Wireless", "AccessPoints", list)
				f.SetProp(devWifi, nmIface+".Device.Wireless", "LastScan", time.Now().UnixMilli())
			})
			return nil
		},
	}, devWifi, nmIface+".Device.Wireless")
}

// WifiOn is the profile the Wi-Fi port works with, "" without one.
func (f *Fake) WifiOn() string {
	f.mu.Lock()
	defer f.mu.Unlock()
	a := objectOf(f.props[devWifi][nmIface+".Device"]["ActiveConnection"])
	id, _ := f.props[a][nmIface+".Connection.Active"]["Uuid"].Value().(string)
	return id
}

// UnplugCable takes the cable out.
func (f *Fake) UnplugCable() {
	f.SetProp(devEth, nmIface+".Device", "State", uint32(20))
	f.SetProp(devEth, nmIface+".Device", "ActiveConnection", dbus.ObjectPath("/"))
	f.SetProp(devEth, nmIface+".Device", "Ip4Config", dbus.ObjectPath("/"))
}

// UseWifi connects the port with the known network.
func (f *Fake) UseWifi() error { return f.onWifi(maxActive, connWifi, WifiUUID) }

func (f *Fake) onWifi(n int, conn dbus.ObjectPath, uuid string) error {
	f.SetProp(devWifi, nmIface+".Device", "Ip4Config", ip4Wifi)
	f.mu.Lock()
	f.wifiActiveLocked("/")
	f.mu.Unlock()
	return f.activate(n, nmConn{conn, uuid, "wifi", "802-11-wireless", devWifi})
}

// wifiActiveLocked makes active the only connection of the Wi-Fi port ("/":
// none).
func (f *Fake) wifiActiveLocked(active dbus.ObjectPath) {
	old, _ := f.props[nmPath][nmIface]["ActiveConnections"].Value().([]dbus.ObjectPath)
	list := []dbus.ObjectPath{}
	for _, a := range old {
		if a != activePath(maxActive) && a != activePath(maxActive-1) {
			list = append(list, a)
		}
	}
	if active != "/" {
		list = append(list, active)
	}
	f.setLocked(nmPath, nmIface, "ActiveConnections", list)
}

func (f *Fake) joinWifi(s map[string]map[string]dbus.Variant, dev, ap dbus.ObjectPath, opts map[string]dbus.Variant) (dbus.ObjectPath, dbus.ObjectPath, map[string]dbus.Variant, *dbus.Error) {
	if err := f.record("AddAndActivateConnection2", ap, opts["persist"]); err != nil {
		return "", "", nil, err
	}
	s["connection"]["uuid"] = dbus.MakeVariant(NewWifiUUID)
	f.mu.Lock()
	f.nm.mem[connNew] = s
	f.mu.Unlock()
	ssid, _ := s["802-11-wireless"]["ssid"].Value().([]byte)
	psk, secured := s["802-11-wireless-security"]["psk"].Value().(string)
	time.AfterFunc(50*time.Millisecond, func() {
		fail := func(old, reason uint32) {
			f.SetProp(devWifi, nmIface+".Device", "State", uint32(30))
			_ = f.conn.Emit(devWifi, nmIface+".Device.StateChanged", uint32(120), old, reason)
		}
		switch {
		case secured && psk != WifiPassword:
			fail(60, 7)
		case string(ssid) == "Silent":
			fail(70, 5)
		case string(ssid) == "Hidden away":
			fail(50, 53)
		default:
			_ = f.onWifi(maxActive-1, connNew, NewWifiUUID)
		}
	})
	return connNew, activePath(maxActive - 1), map[string]dbus.Variant{}, nil
}

// wifiBackLocked undoes what was done to the Wi-Fi port since the checkpoint.
func (f *Fake) wifiBackLocked(c *checkpoint) {
	if c.device != devWifi {
		return
	}
	delete(f.nm.mem, connNew)
	delete(f.nm.disk, connNew)
	f.setLocked(devWifi, nmIface+".Device", "ActiveConnection", c.active)
	f.wifiActiveLocked(c.active)
	state := uint32(30)
	if c.active != "/" {
		state = 100
	}
	f.setLocked(devWifi, nmIface+".Device", "State", state)
}

func (f *Fake) checkpointAdjust(p dbus.ObjectPath, secs uint32) *dbus.Error {
	if err := f.record("CheckpointAdjustRollbackTimeout", p, secs); err != nil {
		return err
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	c := f.nm.points[p]
	if c == nil {
		return dbus.NewError("org.freedesktop.NetworkManager.InvalidArguments", []any{"no such checkpoint"})
	}
	c.timer.Reset(time.Duration(secs) * time.Second)
	return nil
}
