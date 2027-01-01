// SPDX-License-Identifier: MPL-2.0

package fakebus

import (
	"fmt"
	"maps"
	"time"

	"github.com/godbus/dbus/v5"
)

// The address part of the fake NetworkManager: profiles in memory and on
// «disk», and checkpoints that roll back by themselves.

type settings = map[string]map[string]dbus.Variant

type nmState struct {
	mem, disk map[dbus.ObjectPath]settings
	points    map[dbus.ObjectPath]*checkpoint
	made      int
	dhcp      string
}

type checkpoint struct {
	device dbus.ObjectPath
	active dbus.ObjectPath // of the device
	saved  map[dbus.ObjectPath]settings
	timer  *time.Timer
}

// oldAddress is an address in the deprecated form of the IPv6 settings.
type oldAddress struct {
	Address []byte
	Prefix  uint32
	Gateway []byte
}

func newNMState() nmState {
	return nmState{mem: map[dbus.ObjectPath]settings{}, disk: map[dbus.ObjectPath]settings{}, points: map[dbus.ObjectPath]*checkpoint{}, dhcp: "192.168.1.20"}
}

func copyOf(s settings) settings {
	out := settings{}
	for k, v := range s {
		out[k] = maps.Clone(v)
	}
	return out
}

// Profile is the profile of a network in memory, or on the disk (nil: it is
// not there).
func (f *Fake) Profile(uuid string, disk bool) map[string]map[string]dbus.Variant {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, c := range nmConns {
		if c.uuid == uuid {
			if disk {
				return f.nm.disk[c.path]
			}
			return f.nm.mem[c.path]
		}
	}
	return nil
}

// EditProfile changes the profile of a network and gives its port the result,
// as an administrator with nmcli would (before the test talks to it).
func (f *Fake) EditProfile(uuid string, edit func(map[string]map[string]dbus.Variant)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, c := range nmConns {
		if c.uuid == uuid {
			edit(f.nm.mem[c.path])
			f.applyLocked(c.device)
		}
	}
}

// ForgetCheckpoints is a restart of NetworkManager: the profiles in memory
// stay (they are files in /run), the checkpoints do not.
func (f *Fake) ForgetCheckpoints() {
	f.mu.Lock()
	defer f.mu.Unlock()
	for p, c := range f.nm.points {
		c.timer.Stop()
		delete(f.nm.points, p)
	}
	f.setPoints()
}

func (f *Fake) setPoints() {
	list := []dbus.ObjectPath{}
	for p := range f.nm.points {
		list = append(list, p)
	}
	f.setLocked(nmPath, nmIface, "Checkpoints", list)
}

func (f *Fake) profileObject(c nmConn) error {
	s := settings{
		"connection": {"id": dbus.MakeVariant(c.id), "uuid": dbus.MakeVariant(c.uuid), "type": dbus.MakeVariant(c.typ)},
		"ipv4":       {"method": dbus.MakeVariant("auto"), "route-metric": dbus.MakeVariant(int64(100))},
		"ipv6":       {"method": dbus.MakeVariant("auto")},
	}
	if c.typ == "802-11-wireless" {
		s["connection"]["autoconnect"] = dbus.MakeVariant(false)
		s["802-11-wireless"] = map[string]dbus.Variant{"ssid": dbus.MakeVariant([]byte("HomeWiFi"))}
	}
	const iface = nmIface + ".Settings.Connection"
	f.mu.Lock()
	f.nm.mem[c.path] = s
	f.mu.Unlock()
	// Made up by NetworkManager itself, as on a fresh server: in memory only.
	if err := f.object(c.path, iface, map[string]any{"Unsaved": true, "Flags": uint32(3), "Filename": "/run/NetworkManager/system-connections/x.nmconnection"}); err != nil {
		return err
	}
	save := func(s settings, disk bool) {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.nm.mem[c.path] = s
		if disk {
			f.nm.disk[c.path] = copyOf(s)
			f.setLocked(c.path, iface, "Filename", "/etc/NetworkManager/system-connections/x.nmconnection")
		}
		f.setLocked(c.path, iface, "Unsaved", !disk)
		f.setLocked(c.path, iface, "Flags", map[bool]uint32{true: 0, false: 1}[disk])
	}
	return f.conn.ExportMethodTable(map[string]any{
		"GetSettings": func() (map[string]map[string]dbus.Variant, *dbus.Error) {
			f.mu.Lock()
			defer f.mu.Unlock()
			s := copyOf(f.nm.mem[c.path])
			// Every answer of the real one has the old forms too.
			s["ipv6"]["addresses"] = dbus.MakeVariant([]oldAddress{})
			s["ipv6"]["routes"] = dbus.MakeVariant([]oldAddress{})
			return s, nil
		},
		"Update2": func(s map[string]map[string]dbus.Variant, flags uint32, _ map[string]dbus.Variant) (map[string]dbus.Variant, *dbus.Error) {
			if err := f.record("Update2", c.id, flags); err != nil {
				return nil, err
			}
			if v, ok := s["ipv6"]["addresses"]; ok && v.Signature().String() != "a(ayuay)" {
				return nil, dbus.NewError("org.freedesktop.NetworkManager.Settings.Connection.InvalidProperty",
					[]any{"ipv6.addresses: can't set property of type 'a(ayuay)' from value of type '" + v.Signature().String() + "'"})
			}
			save(s, flags&1 != 0)
			return map[string]dbus.Variant{}, nil
		},
		"Save": func() *dbus.Error {
			if err := f.record("Save", c.id); err != nil {
				return err
			}
			f.mu.Lock()
			s := f.nm.mem[c.path]
			f.mu.Unlock()
			save(s, true)
			return nil
		},
	}, c.path, iface)
}

// applyLocked gives the port what the profile of its network says.
func (f *Fake) applyLocked(dev dbus.ObjectPath) {
	if dev != devEth {
		return
	}
	s := f.nm.mem[connWire]["ipv4"]
	addr := []map[string]dbus.Variant{{"address": dbus.MakeVariant(f.nm.dhcp), "prefix": dbus.MakeVariant(uint32(24))}}
	gw, dns := "192.168.1.1", []string{"192.168.1.1"}
	if s["method"].Value() == "manual" {
		addr, _ = s["address-data"].Value().([]map[string]dbus.Variant)
		gw, _ = s["gateway"].Value().(string)
		dns, _ = s["dns-data"].Value().([]string)
	}
	ns := []map[string]dbus.Variant{}
	for _, d := range dns {
		ns = append(ns, map[string]dbus.Variant{"address": dbus.MakeVariant(d)})
	}
	const iface = nmIface + ".IP4Config"
	f.setLocked(ip4Eth, iface, "AddressData", addr)
	f.setLocked(ip4Eth, iface, "Gateway", gw)
	f.setLocked(ip4Eth, iface, "NameserverData", ns)
}

func (f *Fake) checkpointCreate(devs []dbus.ObjectPath, secs, flags uint32) (dbus.ObjectPath, *dbus.Error) {
	if err := f.record("CheckpointCreate", devs, secs, flags); err != nil {
		return "", err
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if len(f.nm.points) > 0 || len(devs) != 1 {
		return "", dbus.NewError("org.freedesktop.NetworkManager.InvalidArguments", []any{"a checkpoint exists"})
	}
	f.nm.made++
	p := dbus.ObjectPath(fmt.Sprintf("/org/freedesktop/NetworkManager/Checkpoint/%d", f.nm.made))
	c := &checkpoint{device: devs[0], active: objectOf(f.props[devs[0]][nmIface+".Device"]["ActiveConnection"]), saved: map[dbus.ObjectPath]settings{}}
	for k, v := range f.nm.mem {
		c.saved[k] = copyOf(v)
	}
	c.timer = time.AfterFunc(time.Duration(secs)*time.Second, func() {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.rollbackLocked(p)
	})
	f.nm.points[p] = c
	f.setPoints()
	return p, nil
}

func (f *Fake) rollbackLocked(p dbus.ObjectPath) bool {
	c := f.nm.points[p]
	if c == nil {
		return false
	}
	c.timer.Stop()
	f.wifiBackLocked(c)
	for k, v := range c.saved {
		if f.nm.disk[k] != nil {
			f.nm.disk[k] = copyOf(v)
		}
		f.nm.mem[k] = v
	}
	f.applyLocked(c.device)
	delete(f.nm.points, p)
	f.setPoints()
	return true
}

func (f *Fake) checkpointDestroy(p dbus.ObjectPath) *dbus.Error {
	if err := f.record("CheckpointDestroy", p); err != nil {
		return err
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	c := f.nm.points[p]
	if c == nil {
		return dbus.NewError("org.freedesktop.NetworkManager.InvalidArguments", []any{"no such checkpoint"})
	}
	c.timer.Stop()
	delete(f.nm.points, p)
	f.setPoints()
	return nil
}

func (f *Fake) checkpointRollback(p dbus.ObjectPath) (map[string]uint32, *dbus.Error) {
	if err := f.record("CheckpointRollback", p); err != nil {
		return nil, err
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.rollbackLocked(p) {
		return nil, dbus.NewError("org.freedesktop.NetworkManager.InvalidArguments", []any{"no such checkpoint"})
	}
	return map[string]uint32{}, nil
}
