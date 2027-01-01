// SPDX-License-Identifier: MPL-2.0

package system

import (
	"context"
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Where the connection breaks (DIST-071): from the cable outwards, and the
// first thing that does not work is the answer.

// NetworkCheck is the answer.
type NetworkCheck struct {
	// Broken is the first step that is bad: cable, address, router, internet,
	// names; "" if all is well.
	Broken string      `json:"broken"`
	Steps  []CheckStep `json:"steps"`
}

// CheckStep is one thing on the way out.
type CheckStep struct {
	What string `json:"what"`
	// State: ok, bad, skipped (something before it is bad), unknown (cannot be
	// checked here).
	State string `json:"state"`
	// Why: portal (the network wants a log-in on a page first), none (no
	// router in the settings), local (the port made up an address itself).
	Why string `json:"why,omitempty"`
	// Device, Kind (ethernet, wifi) and Speed (Mbit/s) of the cable; Address
	// of the server or the router; MS to the internet.
	Device  string `json:"device,omitempty"`
	Kind    string `json:"kind,omitempty"`
	Speed   int    `json:"speed,omitempty"`
	Address string `json:"address,omitempty"`
	MS      int    `json:"ms,omitempty"`
}

// Probe tries to reach the internet by address, past the name servers.
// alpha-admin itself may talk to the home network only.
type Probe func(ctx context.Context) (ok bool, ms int, err error)

// CheckNetwork goes from the cable outwards.
func (n *NetworkManager) CheckNetwork(ctx context.Context, probe Probe) (NetworkCheck, error) {
	st, err := n.Status(ctx)
	if err != nil {
		return NetworkCheck{}, err
	}
	reach := n.Reach
	if reach == nil {
		reach = n.reach
	}
	var out NetworkCheck
	add := func(s CheckStep) {
		if out.Broken != "" {
			s = CheckStep{What: s.What, State: "skipped"}
		} else if s.State == "bad" {
			out.Broken = s.What
		}
		out.Steps = append(out.Steps, s)
	}
	link, home := pickPorts(st.Devices)

	cable := CheckStep{What: "cable", State: "bad"}
	if link != nil {
		cable = CheckStep{What: "cable", State: "ok", Device: link.Interface, Kind: link.Type, Speed: n.speed(link.Interface)}
	}
	add(cable)

	address := CheckStep{What: "address", State: "bad"}
	router := CheckStep{What: "router", State: "bad", Why: "none"}
	port := ""
	if home != nil {
		port = home.Interface
		address.Address, _, _ = strings.Cut(home.IPv4[0], "/")
		address.State = "ok"
		if a, err := netip.ParseAddr(address.Address); err == nil && a.IsLinkLocalUnicast() {
			address.State, address.Why = "bad", "local"
		}
		router.Address = home.Gateway4
	}
	add(address)
	if out.Broken == "" && router.Address != "" {
		router.Why = ""
		router.State = n.answer(ctx, reach, "router", port, router.Address)
	}
	add(router)
	if out.Broken != "" {
		add(CheckStep{What: "internet"})
		add(CheckStep{What: "names"})
		return out, nil
	}

	names := make(chan string, 1)
	go func() { names <- n.answer(ctx, reach, "names", port, "") }()
	internet := CheckStep{What: "internet", State: "unknown"}
	conn := n.connectivity(ctx)
	switch ok, ms, err := probe(ctx); {
	case conn == "portal":
		internet.State, internet.Why = "bad", "portal"
	case err == nil && ok:
		internet.State, internet.MS = "ok", ms
	case conn == "full":
		internet.State = "ok"
	case err == nil:
		internet.State = "bad"
	default:
		n.log().Warn("network check: the internet was not asked", "err", err)
	}
	add(internet)
	add(CheckStep{What: "names", State: <-names})
	return out, nil
}

// pickPorts finds a port with a link, and the port with the way home.
func pickPorts(devices []NetworkDevice) (link, home *NetworkDevice) {
	// What NetworkManager is still working on or gave up has a link too; a
	// Wi-Fi port without a network has not.
	linked := func(d *NetworkDevice) bool {
		switch d.Type {
		case "ethernet":
			return !slices.Contains([]string{"unavailable", "unmanaged", "asleep", "unknown"}, d.State)
		case "wifi":
			return slices.Contains([]string{"ip-config", "ip-check", "secondaries", "activated"}, d.State)
		}
		return false
	}
	for i := range devices {
		d := &devices[i]
		// Links that work go first.
		if linked(d) && (link == nil || link.State != "activated" && d.State == "activated") {
			link = d
		}
		// The address may be on a bridge over the port.
		if d.State == "activated" && len(d.IPv4) > 0 && slices.Contains([]string{"ethernet", "wifi", "bridge", "bond", "vlan"}, d.Type) &&
			(home == nil || home.Gateway4 == "" && d.Gateway4 != "") {
			home = d
		}
	}
	return link, home
}

func (n *NetworkManager) answer(ctx context.Context, reach func(context.Context, string, string, string) (bool, error), what, device, address string) string {
	ctx, cancel := context.WithTimeout(ctx, reachTimeout)
	defer cancel()
	switch ok, err := reach(ctx, what, device, address); {
	case errors.Is(err, errUnknown):
		n.log().Info("network check: not checked", "what", what, "err", err)
		return "unknown"
	case ok:
		return "ok"
	}
	return "bad"
}

// connectivity is what NetworkManager finds with its own page in the internet,
// "" where it does not look: then it says full to everything.
func (n *NetworkManager) connectivity(ctx context.Context) string {
	p, err := n.Bus.getAll(ctx, nmDest, nmPath, nmIface)
	if err != nil || !boolean(p, "ConnectivityCheckAvailable") || !boolean(p, "ConnectivityCheckEnabled") {
		return ""
	}
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	var c uint32
	if err := n.Bus.call(ctx, nmDest, nmPath, nmIface+".CheckConnectivity", []any{&c}); err != nil {
		return ""
	}
	return name(nmConnectivity, c)
}

// speed of a port in Mbit/s; 0: not known, as for Wi-Fi.
func (n *NetworkManager) speed(device string) int {
	b, err := os.ReadFile(filepath.Join("/sys/class/net", filepath.Base(device), "speed"))
	if err != nil {
		return 0
	}
	v, _ := strconv.Atoi(strings.TrimSpace(string(b)))
	return max(v, 0)
}
