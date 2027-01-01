// SPDX-License-Identifier: MPL-2.0

package system

import (
	"cmp"
	"context"
	"encoding/hex"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/godbus/dbus/v5"
)

// Wi-Fi from a browser (DIST-071). As with the address (address.go) a new
// network is only tried: NetworkManager keeps a checkpoint and goes back by
// itself, whatever becomes of alpha-admin. While there is a cable, nothing
// can be lost and the network stays as soon as it works. Without one the
// person who asked may be cut off, so the network waits for them.

// WifiNetwork is one name in the air, however many stations send it.
type WifiNetwork struct {
	// ID is the name in hex: names are bytes, not always text.
	ID   string `json:"id"`
	SSID string `json:"ssid"`
	// Strength of the best station, 0 to 100.
	Strength int `json:"strength"`
	// Bands: 2.4, 5, 6.
	Bands []string `json:"bands"`
	// Security is open, password, or what is not done here: enterprise, wep.
	Security string `json:"security"`
	// Saved is the UUID of the profile of a known network.
	Saved  string `json:"saved,omitempty"`
	Active bool   `json:"active,omitempty"`

	path dbus.ObjectPath
	key  string // key-mgmt of NetworkManager
}

// WifiState is all about Wi-Fi.
type WifiState struct {
	// Device is the port, "" without one.
	Device  string `json:"device,omitempty"`
	Enabled bool   `json:"enabled"`
	// Blocked: a switch on the case keeps the radio off.
	Blocked  bool          `json:"blocked,omitempty"`
	Networks []WifiNetwork `json:"networks"`
	// Saved are the known networks, also those out of reach.
	Saved []WifiSaved `json:"saved"`
	Trial *WifiTrial  `json:"trial,omitempty"`
}

// WifiSaved is a known network.
type WifiSaved struct {
	UUID string `json:"uuid"`
	SSID string `json:"ssid"`
}

// States of a trial.
const (
	WifiConnecting = "connecting"
	WifiWaiting    = "waiting" // it works and waits for a person
	WifiKept       = "kept"
	WifiReturned   = "returned" // taken back, or nobody came
	WifiFailed     = "failed"
)

// WifiTrial is a network that is being tried, or how the last trial ended.
type WifiTrial struct {
	SSID   string `json:"ssid"`
	Device string `json:"device"`
	State  string `json:"state"`
	// Why it failed: password, not_found, no_address, failed.
	Why string `json:"why,omitempty"`
	// Address of the server in the new network.
	Address string `json:"address,omitempty"`
	// Confirm: without the person's word the old network comes back.
	Confirm   bool `json:"confirm"`
	ExpiresIn int  `json:"expires_in"`
}

// Pending tells that the trial goes on.
func (t *WifiTrial) Pending() bool { return t.State == WifiConnecting || t.State == WifiWaiting }

// WifiRequest is the network to join.
type WifiRequest struct {
	// ID of a network in the list, or the SSID of a hidden one.
	ID   string `json:"id,omitempty"`
	SSID string `json:"ssid,omitempty"`
	// Password may be left out for a known or an open network.
	Password string `json:"password,omitempty"`
}

type wifiTrial struct {
	mu       sync.Mutex
	t        WifiTrial
	point    dbus.ObjectPath
	deadline time.Time
	ended    time.Time
	conn     dbus.ObjectPath
	made     bool // conn was made for the trial
	ssid     []byte
}

var (
	pskText = regexp.MustCompile(`^[\x20-\x7e]{8,63}$`)
	pskHex  = regexp.MustCompile(`^[0-9a-fA-F]{64}$`)
)

func ssidText(b []byte) string { return strings.ToValidUTF8(string(b), "\uFFFD") }

func bytesOf(p map[string]dbus.Variant, k string) []byte {
	b, _ := p[k].Value().([]byte)
	return b
}

// security of a station from what it sends (NM80211ApSecurityFlags).
func security(flags, wpa, rsn uint32) (kind, key string) {
	const psk, x8021, sae, owe = 0x100, 0x200, 0x400, 0x800
	switch all := wpa | rsn; {
	case all&psk != 0: // with SAE beside it NetworkManager takes the better one
		return "password", "wpa-psk"
	case all&sae != 0:
		return "password", "sae"
	case all&x8021 != 0:
		return "enterprise", ""
	case all&owe != 0:
		return "open", "owe"
	case flags&1 != 0:
		return "wep", ""
	}
	return "open", ""
}

func band(mhz uint32) string {
	switch {
	case mhz < 3000:
		return "2.4"
	case mhz < 5925:
		return "5"
	}
	return "6"
}

type wifiPort struct {
	path  dbus.ObjectPath
	name  string
	state uint32
	props map[string]dbus.Variant // .Device.Wireless
}

// wifiPort is the first Wi-Fi port; nil without one.
func (n *NetworkManager) wifiPort(ctx context.Context) (*wifiPort, map[string]dbus.Variant, error) {
	p, err := n.Bus.getAll(ctx, nmDest, nmPath, nmIface)
	if err != nil {
		return nil, nil, fmt.Errorf("NetworkManager: %w", err)
	}
	for _, d := range objPaths(p, "Devices") {
		dp, err := n.Bus.getAll(ctx, nmDest, d, nmIface+".Device")
		if err != nil || u32(dp, "DeviceType") != 2 || u32(dp, "State") == 10 {
			continue
		}
		wp, err := n.Bus.getAll(ctx, nmDest, d, nmIface+".Device.Wireless")
		if err != nil {
			return nil, nil, fmt.Errorf("Wi-Fi port %s: %w", d, err)
		}
		return &wifiPort{path: d, name: str(dp, "Interface"), state: u32(dp, "State"), props: wp}, p, nil
	}
	return nil, p, nil
}

type savedWifi struct {
	uuid string
	ssid []byte
	path dbus.ObjectPath
}

func (n *NetworkManager) savedWifi(ctx context.Context) ([]savedWifi, error) {
	var paths []dbus.ObjectPath
	if err := n.Bus.call(ctx, nmDest, nmSettings, nmIface+".Settings.ListConnections", []any{&paths}); err != nil {
		return nil, fmt.Errorf("list connections: %w", err)
	}
	var out []savedWifi
	for _, p := range paths {
		s, err := n.profile(ctx, p)
		if err != nil {
			continue // went away meanwhile
		}
		if str(s["connection"], "type") == "802-11-wireless" {
			out = append(out, savedWifi{str(s["connection"], "uuid"), bytesOf(s["802-11-wireless"], "ssid"), p})
		}
	}
	return out, nil
}

// Wifi is the state and the networks around; with scan they are looked for
// anew, which takes some seconds.
func (n *NetworkManager) Wifi(ctx context.Context, scan bool) (WifiState, error) {
	st := WifiState{Networks: []WifiNetwork{}, Saved: []WifiSaved{}, Trial: n.WifiTrial()}
	dev, p, err := n.wifiPort(ctx)
	if err != nil {
		return st, err
	}
	st.Enabled, st.Blocked = boolean(p, "WirelessEnabled"), !boolean(p, "WirelessHardwareEnabled")
	saved, err := n.savedWifi(ctx)
	if err != nil {
		return st, err
	}
	trial := n.trialConn()
	for _, s := range saved {
		if s.path != trial {
			st.Saved = append(st.Saved, WifiSaved{s.uuid, ssidText(s.ssid)})
		}
	}
	if dev == nil {
		return st, nil
	}
	st.Device = dev.name
	if !st.Enabled || st.Blocked {
		return st, nil
	}
	if scan {
		if dev, err = n.scan(ctx, dev); err != nil {
			return st, err
		}
	}
	best := map[string]*WifiNetwork{}
	active := objPath(dev.props, "ActiveAccessPoint")
	for _, ap := range objPaths(dev.props, "AccessPoints") {
		a, err := n.Bus.getAll(ctx, nmDest, ap, nmIface+".AccessPoint")
		if err != nil {
			continue // out of reach meanwhile
		}
		ssid := bytesOf(a, "Ssid")
		if len(ssid) == 0 {
			continue // hidden
		}
		id, b := hex.EncodeToString(ssid), band(u32(a, "Frequency"))
		w := best[id]
		if w == nil {
			w = &WifiNetwork{ID: id, SSID: ssidText(ssid), Strength: -1}
			best[id] = w
		}
		if !slices.Contains(w.Bands, b) {
			w.Bands = append(w.Bands, b)
		}
		if strength, _ := a["Strength"].Value().(byte); int(strength) > w.Strength {
			w.Strength, w.path = int(strength), ap
			w.Security, w.key = security(u32(a, "Flags"), u32(a, "WpaFlags"), u32(a, "RsnFlags"))
		}
		w.Active = w.Active || ap == active
	}
	for _, s := range saved {
		if w := best[hex.EncodeToString(s.ssid)]; w != nil && s.path != trial {
			w.Saved = s.uuid
		}
	}
	for _, w := range best {
		slices.Sort(w.Bands)
		st.Networks = append(st.Networks, *w)
	}
	slices.SortFunc(st.Networks, func(a, b WifiNetwork) int {
		return cmp.Or(-cmp.Compare(a.Strength, b.Strength), strings.Compare(a.SSID, b.SSID), strings.Compare(a.ID, b.ID))
	})
	return st, nil
}

// scan looks for networks and waits for the end of it.
func (n *NetworkManager) scan(ctx context.Context, dev *wifiPort) (*wifiPort, error) {
	before := i64(dev.props, "LastScan")
	if err := n.Bus.call(ctx, nmDest, dev.path, nmIface+".Device.Wireless.RequestScan", nil, map[string]dbus.Variant{}); err != nil {
		// It refuses when it looked just now: that list is as good.
		n.log().Info("Wi-Fi scan", "err", err)
		return dev, nil
	}
	end := time.Now().Add(12 * time.Second)
	for {
		now, _, err := n.wifiPort(ctx)
		if err != nil {
			return nil, err
		}
		if now == nil {
			return dev, nil
		}
		if i64(now.props, "LastScan") != before || time.Now().After(end) {
			return now, nil
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(250 * time.Millisecond):
		}
	}
}

// otherWay tells whether the server can be reached without this port.
func (n *NetworkManager) otherWay(ctx context.Context, port string) (bool, error) {
	st, err := n.Status(ctx)
	if err != nil {
		return false, err
	}
	return slices.ContainsFunc(st.Devices, func(d NetworkDevice) bool {
		return d.Interface != port && d.State == "activated" && d.Gateway4 != ""
	}), nil
}

// WifiTrial is the running or the last trial; nil without one.
func (n *NetworkManager) WifiTrial() *WifiTrial {
	w := &n.wifi
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.t.State == "" || !w.ended.IsZero() && time.Since(w.ended) > addressMemory {
		return nil
	}
	t := w.t
	if t.Pending() {
		t.ExpiresIn = max(0, int((time.Until(w.deadline)+time.Second-1)/time.Second))
	}
	return &t
}

// trialConn is the profile made for a running trial.
func (n *NetworkManager) trialConn() dbus.ObjectPath {
	w := &n.wifi
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.t.Pending() && w.made {
		return w.conn
	}
	return ""
}

// ConnectWifi begins a trial of a network.
func (n *NetworkManager) ConnectWifi(ctx context.Context, want WifiRequest) (*WifiTrial, error) {
	n.trial.op.Lock()
	defer n.trial.op.Unlock()
	if (want.ID == "") == (want.SSID == "") || len(want.SSID) > 32 || !utf8.ValidString(want.SSID) {
		return nil, invalid("bad_request", "one of id and ssid is required")
	}
	st, err := n.Wifi(ctx, false)
	if err != nil {
		return nil, err
	}
	switch {
	case st.Device == "":
		return nil, conflict("wifi_none", "there is no Wi-Fi port")
	case st.Blocked || !st.Enabled:
		return nil, conflict("wifi_off", "Wi-Fi is turned off")
	}
	if list, err := n.checkpoints(ctx); err != nil {
		return nil, err
	} else if len(list) > 0 {
		return nil, conflict("address_pending", "another change of the network waits for its end")
	}
	ssid, hidden := []byte(want.SSID), true
	net := WifiNetwork{Security: "open", path: "/"}
	if want.Password != "" {
		net.Security, net.key = "password", "wpa-psk"
	}
	if want.ID != "" {
		i := slices.IndexFunc(st.Networks, func(w WifiNetwork) bool { return w.ID == want.ID })
		if i < 0 {
			return nil, conflict("wifi_not_found", "this network is out of reach now")
		}
		net, hidden = st.Networks[i], false
		ssid, _ = hex.DecodeString(net.ID)
	}
	saved, err := n.savedWifi(ctx)
	if err != nil {
		return nil, err
	}
	known := dbus.ObjectPath("")
	if i := slices.IndexFunc(saved, func(s savedWifi) bool { return string(s.ssid) == string(ssid) }); i >= 0 {
		known = saved[i].path
	}
	switch {
	case net.Security != "open" && net.Security != "password":
		return nil, conflict("wifi_unsupported", "networks with this protection cannot be joined here")
	case want.Password == "" && known != "":
	case net.Security == "open":
		known = ""
	case want.Password == "":
		return nil, invalid("password_required", "the network has a password")
	case !pskHex.MatchString(want.Password) && !pskText.MatchString(want.Password) && (net.key != "sae" || len(want.Password) > 63):
		return nil, invalid("password_invalid", "a Wi-Fi password has 8 to 63 characters")
	default:
		known = ""
	}
	dev, _, err := n.wifiPort(ctx)
	if err != nil {
		return nil, err
	} else if dev == nil {
		return nil, conflict("wifi_none", "there is no Wi-Fi port")
	}
	other, err := n.otherWay(ctx, dev.name)
	if err != nil {
		return nil, err
	}
	const deleteNew = uint32(2) // going back takes the new profile away
	ttl := n.ttl()
	var point dbus.ObjectPath
	if err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckpointCreate", []any{&point},
		[]dbus.ObjectPath{dev.path}, uint32((ttl+time.Second-1)/time.Second), deleteNew); err != nil {
		return nil, fmt.Errorf("checkpoint: %w", err)
	}
	w := &n.wifi
	w.mu.Lock()
	w.t = WifiTrial{SSID: ssidText(ssid), Device: dev.name, State: WifiConnecting, Confirm: !other}
	w.point, w.deadline, w.ended, w.conn, w.made, w.ssid = point, time.Now().Add(ttl), time.Time{}, known, known == "", ssid
	w.mu.Unlock()
	go n.tryWifi(dev.path, point, func(ctx context.Context) (dbus.ObjectPath, error) {
		var active dbus.ObjectPath
		if known != "" {
			return known, n.Bus.call(ctx, nmDest, nmPath, nmIface+".ActivateConnection", []any{&active}, known, dev.path, net.path)
		}
		s := profile{
			"connection":      {"id": dbus.MakeVariant(ssidText(ssid)), "type": dbus.MakeVariant("802-11-wireless"), "autoconnect": dbus.MakeVariant(true)},
			"802-11-wireless": {"ssid": dbus.MakeVariant(ssid), "mode": dbus.MakeVariant("infrastructure")},
		}
		if hidden {
			s["802-11-wireless"]["hidden"] = dbus.MakeVariant(true)
		}
		if net.key != "" {
			s["802-11-wireless-security"] = map[string]dbus.Variant{"key-mgmt": dbus.MakeVariant(net.key)}
			if net.Security == "password" {
				s["802-11-wireless-security"]["psk"] = dbus.MakeVariant(want.Password)
			}
		}
		// In memory until it is kept: a power cut leaves nothing behind.
		var conn dbus.ObjectPath
		var res map[string]dbus.Variant
		err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".AddAndActivateConnection2", []any{&conn, &active, &res},
			s, dev.path, net.path, map[string]dbus.Variant{"persist": dbus.MakeVariant("memory")})
		return conn, err
	})
	return n.WifiTrial(), nil
}

// whyNot turns the reason of NetworkManager (NMDeviceStateReason) into words.
// old is the state the port was in when it failed.
func whyNot(old, reason uint32) string {
	switch reason {
	case 53: // ssid not found
		return "not_found"
	case 7, 8, 9, 10, 11: // no secrets, supplicant gone, config failed, failed, timeout
		return "password"
	case 5, 15, 16, 17: // no address
		return "no_address"
	}
	if old >= 70 && old < 100 {
		return "no_address"
	}
	return "failed"
}

// tryWifi joins the network and looks after the trial until its end.
func (n *NetworkManager) tryWifi(dev, point dbus.ObjectPath, join func(context.Context) (dbus.ObjectPath, error)) {
	ctx := context.Background()
	w := &n.wifi
	pending := func() bool {
		w.mu.Lock()
		defer w.mu.Unlock()
		return w.point == point && w.t.Pending()
	}
	step := func(f func()) bool {
		n.trial.op.Lock()
		defer n.trial.op.Unlock()
		if !pending() {
			return false
		}
		f()
		return pending()
	}
	// The failure is told once, in a signal; the properties forget it.
	signals := make(chan *dbus.Signal, 64)
	n.Bus.Conn.Signal(signals)
	defer n.Bus.Conn.RemoveSignal(signals)
	match := []dbus.MatchOption{dbus.WithMatchObjectPath(dev), dbus.WithMatchInterface(nmIface + ".Device"), dbus.WithMatchMember("StateChanged")}
	if err := n.Bus.Conn.AddMatchSignal(match...); err != nil {
		n.log().Warn("Wi-Fi: no signals", "err", err)
	} else {
		defer func() { _ = n.Bus.Conn.RemoveMatchSignal(match...) }()
	}
	// The answer to the request must leave before its connection breaks.
	time.Sleep(min(addressDelay, n.ttl()/10))
	if !step(func() {
		conn, err := join(ctx)
		if err != nil {
			n.log().Warn("Wi-Fi: joining", "err", err)
			n.endWifi(ctx, WifiFailed, "failed")
			return
		}
		w.mu.Lock()
		w.conn = conn
		w.mu.Unlock()
	}) {
		return
	}
	tick := time.NewTicker(min(time.Second, n.ttl()/10))
	defer tick.Stop()
	for {
		why := ""
		select {
		case s := <-signals:
			if s == nil || s.Path != dev || s.Name != nmIface+".Device.StateChanged" || len(s.Body) != 3 {
				continue
			}
			now, _ := s.Body[0].(uint32)
			old, _ := s.Body[1].(uint32)
			reason, _ := s.Body[2].(uint32)
			if now != 120 {
				continue
			}
			why = whyNot(old, reason)
		case <-tick.C:
		}
		if !step(func() { n.lookWifi(ctx, dev, point, why) }) {
			return
		}
	}
}

// lookWifi is one look at the trial. The caller holds op.
func (n *NetworkManager) lookWifi(ctx context.Context, dev, point dbus.ObjectPath, why string) {
	w := &n.wifi
	if why != "" {
		n.endWifi(ctx, WifiFailed, why)
		return
	}
	list, err := n.checkpoints(ctx)
	if err != nil {
		return // NetworkManager is restarting
	}
	w.mu.Lock()
	state, deadline, conn := w.t.State, w.deadline, w.conn
	w.mu.Unlock()
	if !slices.Contains(list, point) || time.Now().After(deadline) {
		if state == WifiConnecting {
			n.endWifi(ctx, WifiFailed, "failed")
		} else {
			n.endWifi(ctx, WifiReturned, "")
		}
		return
	}
	if state != WifiConnecting {
		return
	}
	dp, err := n.Bus.getAll(ctx, nmDest, dev, nmIface+".Device")
	if err != nil || u32(dp, "State") != 100 {
		return
	}
	// Until the new one begins, the port may still have the old network.
	ap, err := n.Bus.getAll(ctx, nmDest, objPath(dp, "ActiveConnection"), nmIface+".Connection.Active")
	if err != nil || objPath(ap, "Connection") != conn {
		return
	}
	address := n.address(ctx, dev, "", nil)
	w.mu.Lock()
	w.t.Address = address
	confirm := w.t.Confirm
	w.mu.Unlock()
	if !confirm {
		if err := n.keepWifi(ctx); err != nil {
			n.log().Warn("Wi-Fi: keeping the network", "err", err)
		}
		return
	}
	// The minute is for the person, not for the radio.
	ttl := n.ttl()
	if err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckpointAdjustRollbackTimeout", nil, point, uint32((ttl+time.Second-1)/time.Second)); err != nil {
		n.log().Warn("Wi-Fi: more time", "err", err)
		ttl = time.Until(deadline)
	}
	w.mu.Lock()
	w.t.State, w.deadline = WifiWaiting, time.Now().Add(ttl)
	w.mu.Unlock()
}

func (w *wifiTrial) finish(state, why string) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.t.State, w.t.Why, w.ended = state, why, time.Now()
}

// endWifi goes back to what was before. The caller holds op.
func (n *NetworkManager) endWifi(ctx context.Context, state, why string) {
	w := &n.wifi
	w.mu.Lock()
	point, conn, made := w.point, w.conn, w.made
	w.mu.Unlock()
	if list, err := n.checkpoints(ctx); err == nil && slices.Contains(list, point) {
		var res map[string]uint32
		if err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckpointRollback", []any{&res}, point); err != nil {
			n.log().Warn("Wi-Fi: rollback", "err", err)
		}
	}
	// After a restart NetworkManager knows no checkpoint, but still the profile.
	if made && conn != "" {
		if saved, err := n.savedWifi(ctx); err == nil && slices.ContainsFunc(saved, func(s savedWifi) bool { return s.path == conn && string(s.ssid) == string(w.ssid) }) {
			if err := n.Bus.call(ctx, nmDest, conn, nmIface+".Settings.Connection.Delete", nil); err != nil {
				n.log().Warn("Wi-Fi: removing the tried network", "err", err)
			}
		}
	}
	w.finish(state, why)
	n.log().Info("Wi-Fi: the old network is back", "state", state, "why", why)
}

// keepWifi makes the network permanent. The caller holds op.
func (n *NetworkManager) keepWifi(ctx context.Context) error {
	w := &n.wifi
	w.mu.Lock()
	point, conn, made, ssid := w.point, w.conn, w.made, w.ssid
	w.mu.Unlock()
	if made {
		if err := n.Bus.call(ctx, nmDest, conn, nmIface+".Settings.Connection.Save", nil); err != nil {
			return fmt.Errorf("save the network: %w", err)
		}
	}
	if err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckpointDestroy", nil, point); err != nil {
		return fmt.Errorf("end the trial: %w", err)
	}
	w.finish(WifiKept, "")
	if !made {
		return nil
	}
	// The same network with the old password would be tried again.
	saved, err := n.savedWifi(ctx)
	if err != nil {
		return nil //nolint:nilerr // the network is kept; only the old one stays too
	}
	for _, s := range saved {
		if s.path != conn && string(s.ssid) == string(ssid) {
			if err := n.Bus.call(ctx, nmDest, s.path, nmIface+".Settings.Connection.Delete", nil); err != nil {
				n.log().Warn("Wi-Fi: removing the old password", "err", err)
			}
		}
	}
	return nil
}

// KeepWifi is the person's word that the new network is right.
func (n *NetworkManager) KeepWifi(ctx context.Context) (*WifiTrial, error) {
	n.trial.op.Lock()
	defer n.trial.op.Unlock()
	if t := n.WifiTrial(); t == nil || t.State != WifiWaiting {
		return nil, conflict("wifi_not_pending", "no Wi-Fi network waits for a confirmation")
	}
	if err := n.keepWifi(ctx); err != nil {
		return nil, err
	}
	return n.WifiTrial(), nil
}

// RevertWifi goes back to the old network now.
func (n *NetworkManager) RevertWifi(ctx context.Context) (*WifiTrial, error) {
	n.trial.op.Lock()
	defer n.trial.op.Unlock()
	if t := n.WifiTrial(); t == nil || !t.Pending() {
		return nil, conflict("wifi_not_pending", "no Wi-Fi network is being tried")
	}
	n.endWifi(ctx, WifiReturned, "")
	return n.WifiTrial(), nil
}

// ForgetWifi removes a known network with its password.
func (n *NetworkManager) ForgetWifi(ctx context.Context, uuid string) error {
	n.trial.op.Lock()
	defer n.trial.op.Unlock()
	if t := n.WifiTrial(); t != nil && t.Pending() {
		return conflict("address_pending", "another change of the network waits for its end")
	}
	saved, err := n.savedWifi(ctx)
	if err != nil {
		return err
	}
	i := slices.IndexFunc(saved, func(s savedWifi) bool { return s.uuid == uuid })
	if i < 0 {
		return errf(ErrNotFound, "no such Wi-Fi network")
	}
	active, err := n.active(ctx)
	if err != nil {
		return err
	}
	if a, on := active[uuid]; on {
		if other, err := n.otherWay(ctx, a.device); err != nil {
			return err
		} else if !other {
			return conflict("wifi_only_way", "the server is connected through this network only")
		}
	}
	return n.Bus.call(ctx, nmDest, saved[i].path, nmIface+".Settings.Connection.Delete", nil)
}
