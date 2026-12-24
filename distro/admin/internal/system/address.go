// SPDX-License-Identifier: MPL-2.0

package system

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"
)

// Changing the address of the server (DIST-039). A wrong address cuts the
// administrator off, so new settings are only tried: NetworkManager keeps a
// checkpoint and goes back to it by itself unless a person confirms them in
// time. What protects from what:
//
//   - nobody confirms, the connection is lost, alpha-admin stops or crashes:
//     the checkpoint is NetworkManager's, it needs nobody;
//   - the power goes or the server restarts: until the confirmation the new
//     settings are in memory only, the old ones stay on the disk;
//   - NetworkManager restarts and forgets the checkpoint: alpha-admin sees
//     that and puts the old settings back.

// ErrInvalid: a value of the request cannot be used.
var ErrInvalid = errors.New("invalid")

// CodeError is an error with a stable code for the interfaces.
type CodeError struct {
	Code string
	Kind error // ErrInvalid, ErrConflict…
	Text string
}

func (e *CodeError) Error() string { return e.Text }

// Unwrap is the kind of the error.
func (e *CodeError) Unwrap() error { return e.Kind }

func invalid(code, format string, args ...any) error {
	return &CodeError{Code: code, Kind: ErrInvalid, Text: fmt.Sprintf(format, args...)}
}

func conflict(code, format string, args ...any) error {
	return &CodeError{Code: code, Kind: ErrConflict, Text: fmt.Sprintf(format, args...)}
}

// IPv4Settings are the IPv4 settings of a saved network.
type IPv4Settings struct {
	// Method is auto (DHCP) or manual; a profile may also have others.
	Method  string   `json:"method"`
	Address string   `json:"address,omitempty"`
	Prefix  int      `json:"prefix,omitempty"`
	Gateway string   `json:"gateway,omitempty"`
	DNS     []string `json:"dns,omitempty"`
}

// SavedIPv4 are the settings of a saved network with what this file leaves
// alone: with the method auto DNS are the network's own name servers.
type SavedIPv4 struct {
	IPv4Settings
	// Extra are the fixed addresses besides the one that is changed here,
	// "192.168.1.21/24".
	Extra []string `json:"extra,omitempty"`
}

// AddressSettings is what a person may change.
type AddressSettings struct {
	IPv4 IPv4Settings `json:"ipv4"`
	// IPv6 is auto or disabled; "" leaves it as it is.
	IPv6 string `json:"ipv6,omitempty"`
}

// States of an address change.
const (
	AddressApplying = "applying" // accepted, not in force yet
	AddressWaiting  = "waiting"  // in force, waits for a person
	AddressKept     = "kept"
	AddressReturned = "returned" // the old settings are back
	AddressFailed   = "failed"   // the new ones could not be applied; the old ones are back
)

// AddressChange is the running change, or how the last one ended.
type AddressChange struct {
	UUID       string `json:"uuid"`
	Connection string `json:"connection"`
	Device     string `json:"device"`
	State      string `json:"state"`
	Method     string `json:"method"`
	// Address is the new address: the one typed, or the one the router gave.
	Address string `json:"address,omitempty"`
	// Previous is the address before the change.
	Previous string `json:"previous,omitempty"`
	// Ready: the port has the new address, so it may be confirmed.
	Ready     bool `json:"ready"`
	ExpiresIn int  `json:"expires_in"` // seconds
	// Checks tell what works with the new settings (reach.go). They do not
	// decide: a network without internet is a network too.
	Checks []AddressCheck `json:"checks,omitempty"`
}

// Pending tells that the change still waits for its end.
func (c *AddressChange) Pending() bool {
	return c.State == AddressApplying || c.State == AddressWaiting
}

// Defaults of the trial.
const (
	AddressTTL = time.Minute
	// The answer to the request must leave before its connection breaks.
	addressDelay = time.Second
	// How long the end of the last change is told.
	addressMemory = 10 * time.Minute
)

type profile = map[string]map[string]dbus.Variant

// addressTrial is the state of NetworkManager.ChangeAddress and what follows.
type addressTrial struct {
	op sync.Mutex // one operation at a time
	mu sync.Mutex // guards what is below

	change     AddressChange
	deadline   time.Time
	ended      time.Time
	old        profile
	extra      []string // addresses of the port that are not the one on trial
	conn       dbus.ObjectPath
	device     dbus.ObjectPath
	checkpoint dbus.ObjectPath
}

var editable = []string{"802-3-ethernet", "802-11-wireless", "bridge", "bond", "team", "vlan"}

func (n *NetworkManager) ttl() time.Duration {
	if n.AddressTTL > 0 {
		return n.AddressTTL
	}
	return AddressTTL
}

func (n *NetworkManager) log() *slog.Logger {
	if n.Log != nil {
		return n.Log
	}
	return slog.New(slog.DiscardHandler)
}

func hostAddr(s string) (netip.Addr, bool) {
	a, err := netip.ParseAddr(s)
	return a, err == nil && a.Zone() == "" && !a.Is4In6() && a.IsValid() && !a.IsUnspecified() && !a.IsLoopback() && !a.IsMulticast() &&
		a != netip.AddrFrom4([4]byte{255, 255, 255, 255})
}

// ends are the first and the last address of a network: its own and the one
// for everybody. A /31 has neither.
func ends(p netip.Prefix) (first, last netip.Addr) {
	b := p.Masked().Addr().As4()
	first = netip.AddrFrom4(b)
	v := uint32(b[0])<<24 | uint32(b[1])<<16 | uint32(b[2])<<8 | uint32(b[3])
	v |= ^uint32(0) >> p.Bits()
	return first, netip.AddrFrom4([4]byte{byte(v >> 24), byte(v >> 16), byte(v >> 8), byte(v)})
}

// Check tells what is wrong with the settings by themselves.
func (s *AddressSettings) Check() error {
	switch s.IPv6 {
	case "", "auto", "disabled":
	default:
		return invalid("bad_request", "ipv6 must be auto or disabled")
	}
	v4 := s.IPv4
	switch v4.Method {
	case "auto":
		if v4.Address != "" || v4.Prefix != 0 || v4.Gateway != "" || len(v4.DNS) > 0 {
			return invalid("bad_request", "with the method auto the router gives the rest")
		}
		return nil
	case "manual":
	default:
		return invalid("bad_request", "ipv4.method must be auto or manual")
	}
	a, ok := hostAddr(v4.Address)
	if !ok || !a.Is4() || a.As4()[0] == 0 || a.As4()[0] >= 240 {
		return invalid("address_invalid", "%q is not an IPv4 address of a machine", v4.Address)
	}
	if v4.Prefix < 8 || v4.Prefix > 31 {
		return invalid("prefix_invalid", "the prefix must be 8 to 31")
	}
	net := netip.PrefixFrom(a, v4.Prefix)
	first, last := ends(net)
	edge := func(x netip.Addr) bool { return v4.Prefix < 31 && (x == first || x == last) }
	if edge(a) {
		return invalid("address_invalid", "%s is not the address of a machine in %s", a, net.Masked())
	}
	if v4.Gateway != "" {
		g, ok := hostAddr(v4.Gateway)
		if !ok || !g.Is4() || g == a || edge(g) || !net.Contains(g) {
			return invalid("gateway_invalid", "the router must be another machine in %s", net.Masked())
		}
		if len(v4.DNS) == 0 {
			return invalid("dns_required", "without a name server there is no internet")
		}
	}
	if len(v4.DNS) > 4 {
		return invalid("dns_invalid", "at most four name servers")
	}
	for _, d := range v4.DNS {
		if x, ok := hostAddr(d); !ok || !x.Is4() {
			return invalid("dns_invalid", "%q is not an IPv4 address of a name server", d)
		}
	}
	return nil
}

// target finds the active network and its port.
func (n *NetworkManager) target(ctx context.Context, uuid string) (conn dbus.ObjectPath, dev dbus.ObjectPath, err error) {
	if conn, err = n.connectionPath(ctx, uuid); err != nil {
		return "", "", err
	}
	active, err := n.active(ctx)
	if err != nil {
		return "", "", err
	}
	a, ok := active[uuid]
	if !ok || a.port == "" {
		return "", "", conflict("network_not_active", "connection %s is not active: its address cannot be tried", uuid)
	}
	return conn, a.port, nil
}

func (n *NetworkManager) profile(ctx context.Context, p dbus.ObjectPath) (profile, error) {
	var s profile
	if err := n.Bus.call(ctx, nmDest, p, nmIface+".Settings.Connection.GetSettings", []any{&s}); err != nil {
		return nil, fmt.Errorf("connection %s: %w", p, err)
	}
	// NetworkManager gives addresses and routes twice. The old forms are arrays
	// of structures, which do not survive the way through Go's types: sent back,
	// they are refused. The new ones say the same.
	for _, ip := range []string{"ipv4", "ipv6"} {
		delete(s[ip], "addresses")
		delete(s[ip], "routes")
	}
	return s, nil
}

// CheckAddress tells whether ChangeAddress would accept the settings.
func (n *NetworkManager) CheckAddress(ctx context.Context, uuid string, want AddressSettings) error {
	if err := want.Check(); err != nil {
		return err
	}
	if c := n.AddressChange(ctx); c != nil && c.Pending() {
		return conflict("address_pending", "another change of the address waits for its confirmation")
	}
	conn, dev, err := n.target(ctx, uuid)
	if err != nil {
		return err
	}
	s, err := n.profile(ctx, conn)
	if err != nil {
		return err
	}
	if t := str(s["connection"], "type"); !slices.Contains(editable, t) {
		return errf(ErrForbidden, "the address of a %s connection is not changed here", t)
	}
	if c := controllerOf(s); c != "" {
		return conflict("address_of_port", "the port is a part of %s, which has the address", c)
	}
	if want.IPv4.Method != "manual" {
		return nil
	}
	st, err := n.Status(ctx)
	if err != nil {
		return err
	}
	name := n.portName(ctx, dev)
	for _, d := range st.Devices {
		for _, a := range d.IPv4 {
			if d.Interface != name && strings.HasPrefix(a, want.IPv4.Address+"/") {
				return invalid("address_taken", "port %s of this server has the address %s", d.Interface, want.IPv4.Address)
			}
		}
	}
	return nil
}

func (n *NetworkManager) portName(ctx context.Context, dev dbus.ObjectPath) string {
	p, _ := n.Bus.getAll(ctx, nmDest, dev, nmIface+".Device")
	return str(p, "Interface")
}

// controllerOf is the bridge or bond a network's port belongs to, "" without
// one. Such a port gets no address of its own.
func controllerOf(s profile) string {
	c := s["connection"]
	for _, k := range []string{"controller", "master", "port-type", "slave-type"} {
		if v := str(c, k); v != "" {
			return v
		}
	}
	return ""
}

func addressList(p profile) []map[string]dbus.Variant {
	list, _ := p["ipv4"]["address-data"].Value().([]map[string]dbus.Variant)
	return list
}

// apply puts the settings into a copy of the profile. Everything else in it
// (other addresses, routes, metrics, search domains) stays; so do the own name
// servers of a network that keeps getting its address from the router.
func (s AddressSettings) apply(old profile) profile {
	out := profile{}
	for k, v := range old {
		out[k] = maps.Clone(v)
	}
	for _, ip := range []string{"ipv4", "ipv6"} {
		if out[ip] == nil {
			out[ip] = map[string]dbus.Variant{}
		}
	}
	v4, was := out["ipv4"], str(old["ipv4"], "method")
	if s.IPv4.Method != "auto" || was != "auto" {
		list := addressList(old)
		main := map[string]dbus.Variant{}
		if was != "auto" && len(list) > 0 {
			main, list = maps.Clone(list[0]), list[1:]
		}
		// dns is the old form of dns-data.
		for _, k := range []string{"address-data", "address-labels", "gateway", "dns", "dns-data", "ignore-auto-dns"} {
			delete(v4, k)
		}
		v4["method"] = dbus.MakeVariant(s.IPv4.Method)
		if s.IPv4.Method == "manual" {
			main["address"], main["prefix"] = dbus.MakeVariant(s.IPv4.Address), dbus.MakeVariant(uint32(s.IPv4.Prefix))
			rest := list
			list = []map[string]dbus.Variant{main}
			for _, a := range rest {
				if str(a, "address") != s.IPv4.Address {
					list = append(list, a)
				}
			}
			if s.IPv4.Gateway != "" {
				v4["gateway"] = dbus.MakeVariant(s.IPv4.Gateway)
			}
			if len(s.IPv4.DNS) > 0 {
				v4["dns-data"] = dbus.MakeVariant(s.IPv4.DNS)
			}
		}
		if len(list) > 0 {
			v4["address-data"] = dbus.MakeVariant(list)
		}
	}
	switch s.IPv6 {
	case "", str(old["ipv6"], "method"):
	case "disabled": // NetworkManager takes nothing else with it
		out["ipv6"] = map[string]dbus.Variant{"method": dbus.MakeVariant("disabled")}
	default:
		for _, k := range []string{"address-data", "gateway"} {
			delete(out["ipv6"], k)
		}
		out["ipv6"]["method"] = dbus.MakeVariant(s.IPv6)
	}
	return out
}

// ipv4Of reads the settings a person sees back from a profile.
func ipv4Of(s profile) *SavedIPv4 {
	p := s["ipv4"]
	out := &SavedIPv4{IPv4Settings: IPv4Settings{Method: str(p, "method"), Gateway: str(p, "gateway"), DNS: strs(p, "dns-data")}}
	for i, a := range addressList(s) {
		if i == 0 && out.Method != "auto" {
			out.Address, out.Prefix = str(a, "address"), int(u32(a, "prefix"))
			continue
		}
		out.Extra = append(out.Extra, fmt.Sprintf("%s/%d", str(a, "address"), u32(a, "prefix")))
	}
	return out
}

// sameAddress compares what this file changes.
func sameAddress(a, b profile) bool {
	x, y := ipv4Of(a), ipv4Of(b)
	return x.Method == y.Method && x.Address == y.Address && x.Prefix == y.Prefix && x.Gateway == y.Gateway &&
		slices.Equal(x.DNS, y.DNS) && slices.Equal(x.Extra, y.Extra) && str(a["ipv6"], "method") == str(b["ipv6"], "method")
}

// Flags of Settings.Connection.Update2.
const (
	updateToDisk   = uint32(1)
	updateInMemory = uint32(2) // the file on the disk stays as it is
)

func (n *NetworkManager) update(ctx context.Context, conn dbus.ObjectPath, s profile, flags uint32) error {
	var res map[string]dbus.Variant
	return n.Bus.call(ctx, nmDest, conn, nmIface+".Settings.Connection.Update2", []any{&res}, s, flags, map[string]dbus.Variant{})
}

func (n *NetworkManager) checkpoints(ctx context.Context) ([]dbus.ObjectPath, error) {
	p, err := n.Bus.getAll(ctx, nmDest, nmPath, nmIface)
	if err != nil {
		return nil, fmt.Errorf("NetworkManager: %w", err)
	}
	return objPaths(p, "Checkpoints"), nil
}

// ChangeAddress starts the trial of new settings of an active network. It
// returns before they are in force: the connection of the person who asked
// may not survive them.
func (n *NetworkManager) ChangeAddress(ctx context.Context, uuid string, want AddressSettings) (*AddressChange, error) {
	t := &n.trial
	t.op.Lock()
	defer t.op.Unlock()
	if err := n.CheckAddress(ctx, uuid, want); err != nil {
		return nil, err
	}
	if list, err := n.checkpoints(ctx); err != nil {
		return nil, err
	} else if len(list) > 0 {
		// Left by alpha-admin before its restart, or another tool's.
		return nil, conflict("address_pending", "NetworkManager waits for the end of another change")
	}
	conn, dev, err := n.target(ctx, uuid)
	if err != nil {
		return nil, err
	}
	old, err := n.profile(ctx, conn)
	if err != nil {
		return nil, err
	}
	// A profile NetworkManager made up itself exists in memory only. After a
	// power cut it would not make it again, once it was changed: the old
	// settings go to the disk first.
	cp, err := n.Bus.getAll(ctx, nmDest, conn, nmIface+".Settings.Connection")
	if err != nil {
		return nil, fmt.Errorf("connection %s: %w", conn, err)
	}
	if boolean(cp, "Unsaved") || u32(cp, "Flags")&1 != 0 || !strings.HasPrefix(str(cp, "Filename"), "/etc/") {
		if err := n.update(ctx, conn, old, updateToDisk); err != nil {
			return nil, fmt.Errorf("save the present settings: %w", err)
		}
	}
	ttl := n.ttl()
	var point dbus.ObjectPath
	if err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckpointCreate", []any{&point},
		[]dbus.ObjectPath{dev}, uint32((ttl+time.Second-1)/time.Second), uint32(0)); err != nil {
		return nil, fmt.Errorf("checkpoint: %w", err)
	}
	changed := want.apply(old)
	if err := n.update(ctx, conn, changed, updateInMemory); err != nil {
		_ = n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckpointDestroy", nil, point)
		return nil, fmt.Errorf("new settings: %w", err)
	}
	c := AddressChange{UUID: uuid, Connection: str(old["connection"], "id"), Device: n.portName(ctx, dev), State: AddressApplying,
		Method: want.IPv4.Method, Address: want.IPv4.Address, Previous: n.address(ctx, dev, "", ipv4Of(old).Extra)}
	// Not asked yet, and told so: nobody should take a new address for one
	// that works.
	c.Checks = []AddressCheck{{What: "router", Address: want.IPv4.Gateway, State: CheckRunning}, {What: "names", State: CheckRunning}}
	t.mu.Lock()
	t.change, t.deadline, t.ended = c, time.Now().Add(ttl), time.Time{}
	t.old, t.extra, t.conn, t.device, t.checkpoint = old, ipv4Of(changed).Extra, conn, dev, point
	t.mu.Unlock()
	go n.watch(point)
	return n.AddressChange(ctx), nil
}

// address is the IPv4 address of a port: want if it has it; without want the
// first one that is not in extra ("address/prefix").
func (n *NetworkManager) address(ctx context.Context, dev dbus.ObjectPath, want string, extra []string) string {
	d, err := n.device(ctx, dev)
	if err != nil || d.State != "activated" {
		return ""
	}
	for _, full := range d.IPv4 {
		a, _, _ := strings.Cut(full, "/")
		if a == want || want == "" && !slices.Contains(extra, full) {
			return a
		}
	}
	return ""
}

// AddressChange is the running or the last change, nil without one.
func (n *NetworkManager) AddressChange(ctx context.Context) *AddressChange {
	t := &n.trial
	t.mu.Lock()
	c, deadline, dev, extra := t.change, t.deadline, t.device, t.extra
	if c.State == "" || !t.ended.IsZero() && time.Since(t.ended) > addressMemory {
		t.mu.Unlock()
		return nil
	}
	t.mu.Unlock()
	if !c.Pending() {
		return &c
	}
	c.ExpiresIn = max(0, int((time.Until(deadline)+time.Second-1)/time.Second))
	if c.State == AddressWaiting {
		if a := n.address(ctx, dev, c.Address, extra); a != "" {
			c.Address, c.Ready = a, true
		}
	}
	return &c
}

// finish ends the change. The caller holds op.
func (t *addressTrial) finish(state, address string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.change.State, t.ended, t.old = state, time.Now(), nil
	if address != "" {
		t.change.Address = address
	}
}

// KeepAddress makes the tried settings permanent.
func (n *NetworkManager) KeepAddress(ctx context.Context) (*AddressChange, error) {
	t := &n.trial
	t.op.Lock()
	defer t.op.Unlock()
	c := n.AddressChange(ctx)
	if c == nil || !c.Pending() {
		return nil, conflict("address_not_pending", "no change of the address waits for a confirmation")
	}
	if !c.Ready {
		return nil, conflict("address_not_ready", "port %s does not have the new address yet", c.Device)
	}
	if list, err := n.checkpoints(ctx); err != nil {
		return nil, err
	} else if !slices.Contains(list, t.checkpoint) {
		return nil, conflict("address_not_pending", "the time is over, the old settings are back")
	}
	// To the disk first: if the second step fails, NetworkManager goes back
	// and takes the file with it.
	if err := n.Bus.call(ctx, nmDest, t.conn, nmIface+".Settings.Connection.Save", nil); err != nil {
		return nil, fmt.Errorf("save the new settings: %w", err)
	}
	if err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckpointDestroy", nil, t.checkpoint); err != nil {
		return nil, fmt.Errorf("end the trial: %w", err)
	}
	t.finish(AddressKept, c.Address)
	return n.AddressChange(ctx), nil
}

// RevertAddress goes back to the old settings now.
func (n *NetworkManager) RevertAddress(ctx context.Context) (*AddressChange, error) {
	t := &n.trial
	t.op.Lock()
	defer t.op.Unlock()
	if c := n.AddressChange(ctx); c == nil || !c.Pending() {
		return nil, conflict("address_not_pending", "no change of the address waits for a confirmation")
	}
	if err := n.goBack(ctx, AddressReturned); err != nil {
		return nil, err
	}
	return n.AddressChange(ctx), nil
}

// goBack rolls NetworkManager back, makes sure that the old settings are in
// force and ends the change with state. The caller holds op.
func (n *NetworkManager) goBack(ctx context.Context, state string) error {
	t := &n.trial
	if list, err := n.checkpoints(ctx); err != nil {
		return err
	} else if slices.Contains(list, t.checkpoint) {
		var res map[string]uint32
		if err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckpointRollback", []any{&res}, t.checkpoint); err != nil {
			n.log().Warn("address change: rollback", "err", err)
		}
	}
	// After a restart of NetworkManager the objects have other paths.
	conn, err := n.connectionPath(ctx, t.change.UUID)
	if err != nil {
		return err
	}
	now, err := n.profile(ctx, conn)
	if err != nil {
		return err
	}
	if !sameAddress(now, t.old) {
		n.log().Warn("address change: NetworkManager did not go back, the old settings are put back here", "uuid", t.change.UUID)
		if err := n.update(ctx, conn, t.old, updateToDisk); err != nil {
			return fmt.Errorf("old settings: %w", err)
		}
		if err := n.Up(ctx, t.change.UUID); err != nil {
			return err
		}
	}
	t.finish(state, "")
	n.log().Info("address change: the old settings are back", "uuid", t.change.UUID, "state", state)
	return nil
}

// watch applies the new settings and then looks after the trial until its end.
func (n *NetworkManager) watch(point dbus.ObjectPath) {
	ctx := context.Background()
	t := &n.trial
	// step runs f unless the trial has ended; it tells whether it goes on.
	step := func(f func()) bool {
		t.op.Lock()
		defer t.op.Unlock()
		pending := func() bool {
			t.mu.Lock()
			defer t.mu.Unlock()
			return t.checkpoint == point && t.change.Pending()
		}
		if !pending() {
			return false
		}
		f()
		return pending()
	}
	back := func(state string) {
		if err := n.goBack(ctx, state); err != nil {
			n.log().Warn("address change: going back, trying again", "err", err)
		}
	}
	time.Sleep(min(addressDelay, n.ttl()/10))
	failed := false
	on := step(func() {
		if err := n.reapply(ctx, t.conn, t.device); err != nil {
			n.log().Warn("address change: the new settings do not apply", "err", err)
			failed = true
			back(AddressFailed)
			return
		}
		t.mu.Lock()
		t.change.State = AddressWaiting
		t.mu.Unlock()
	})
	if on {
		go n.look(point)
	}
	for on {
		time.Sleep(min(time.Second, n.ttl()/10))
		on = step(func() {
			list, err := n.checkpoints(ctx)
			switch {
			case failed:
				back(AddressFailed)
			case err != nil: // NetworkManager is restarting
			case !slices.Contains(list, point), time.Now().After(t.deadline):
				back(AddressReturned)
			}
		})
	}
}

// reapply puts the profile in force on its port. Reapply does not take the
// link down (a bridge would lose its ports); where it cannot, the network is
// connected again.
func (n *NetworkManager) reapply(ctx context.Context, conn, dev dbus.ObjectPath) error {
	err := n.Bus.call(ctx, nmDest, dev, nmIface+".Device.Reapply", nil, profile{}, uint64(0), uint32(0))
	if err == nil {
		return nil
	}
	n.log().Info("address change: reapply refused, connecting again", "err", err)
	var active dbus.ObjectPath
	return n.Bus.call(ctx, nmDest, nmPath, nmIface+".ActivateConnection", []any{&active}, conn, dev, dbus.ObjectPath("/"))
}
