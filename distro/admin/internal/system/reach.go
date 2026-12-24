// SPDX-License-Identifier: MPL-2.0

package system

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/godbus/dbus/v5"
)

// What works with new address settings (DIST-039). A port takes any address,
// so having it says nothing about the router and the name servers: they are
// asked while the person decides.

// AddressCheck is one thing the new settings are for.
type AddressCheck struct {
	// What is router or names (of sites in the internet).
	What string `json:"what"`
	// Address of the router.
	Address string `json:"address,omitempty"`
	// State is checking, ok, silent (no answer so far, asked again) or none
	// (no router in the settings).
	State string `json:"state"`
}

// States of a check.
const (
	CheckRunning = "checking"
	CheckOK      = "ok"
	CheckSilent  = "silent"
	CheckNone    = "none"

	checkUnknown = "unknown" // cannot be done here: left out of the answer
)

const (
	reachTimeout = 4 * time.Second
	// A port just moved may need a moment: no answer means nothing before.
	reachGrace = 3 * time.Second
)

// errUnknown: this check cannot be done here; nothing is said about it.
var errUnknown = errors.New("cannot be checked")

// look asks the router and the names until they answer or the trial ends.
func (n *NetworkManager) look(point dbus.ObjectPath) {
	ctx := context.Background()
	t := &n.trial
	reach := n.Reach
	if reach == nil {
		reach = n.reach
	}
	done := map[AddressCheck]string{} // by what and address
	var since time.Time
	for {
		t.mu.Lock()
		on, dev, port := t.checkpoint == point && t.change.Pending(), t.device, t.change.Device
		t.mu.Unlock()
		if !on {
			return
		}
		pause := min(time.Second, n.ttl()/10)
		if c := n.AddressChange(ctx); c == nil || !c.Ready {
			time.Sleep(pause)
			continue
		}
		if since.IsZero() {
			since = time.Now()
		}
		d, err := n.device(ctx, dev)
		if err != nil {
			time.Sleep(pause)
			continue
		}
		list := []AddressCheck{{What: "router", State: CheckNone}}
		if d.Gateway4 != "" {
			list = []AddressCheck{{What: "router", Address: d.Gateway4}, {What: "names"}}
		}
		publish := func() {
			var out []AddressCheck
			for _, c := range list {
				if c.State == "" {
					if c.State = done[c]; c.State == "" {
						c.State = CheckRunning
					}
				}
				if c.State != checkUnknown {
					out = append(out, c)
				}
			}
			t.mu.Lock()
			if t.checkpoint == point && t.change.Pending() {
				t.change.Checks = out
			}
			t.mu.Unlock()
		}
		publish()
		var ask []AddressCheck
		for _, c := range list {
			if c.State == "" && done[c] != CheckOK && done[c] != checkUnknown {
				ask = append(ask, c)
			}
		}
		var wg sync.WaitGroup
		var mu sync.Mutex // guards done and publish from here
		for _, c := range ask {
			wg.Add(1)
			go func() {
				defer wg.Done()
				ctx, cancel := context.WithTimeout(ctx, reachTimeout)
				defer cancel()
				answers, err := reach(ctx, c.What, port, c.Address)
				mu.Lock()
				defer mu.Unlock()
				switch {
				case errors.Is(err, errUnknown):
					n.log().Info("address change: not checked", "what", c.What, "err", err)
					done[c] = checkUnknown
				case answers:
					done[c] = CheckOK
				case time.Since(since) >= min(reachGrace, n.ttl()/10):
					done[c] = CheckSilent
				}
				publish()
			}()
		}
		wg.Wait()
		time.Sleep(pause)
	}
}

func (n *NetworkManager) reach(ctx context.Context, what, device, address string) (bool, error) {
	if what == "router" {
		return routerAnswers(ctx, address)
	}
	return n.namesFound(ctx, device)
}

// routerAnswers tells whether a machine of the home network has the address:
// a packet to it makes the kernel ask, and the answer is in its table. No
// raw sockets, and a router that drops everything is seen too.
func routerAnswers(ctx context.Context, address string) (bool, error) {
	for {
		c, err := (&net.Dialer{}).DialContext(ctx, "udp4", net.JoinHostPort(address, "9")) // discard
		if err == nil {
			_, err = c.Write([]byte{0})
			c.Close()
		}
		if errors.Is(err, syscall.EPERM) || errors.Is(err, syscall.EACCES) {
			// A router outside the home ranges: the unit does not let us there.
			return false, fmt.Errorf("%w: %w", errUnknown, err)
		}
		table, err := os.ReadFile("/proc/net/arp")
		if err != nil {
			return false, fmt.Errorf("%w: %w", errUnknown, err)
		}
		if inNeighbours(string(table), address) {
			return true, nil
		}
		select {
		case <-ctx.Done():
			return false, nil
		case <-time.After(200 * time.Millisecond):
		}
	}
}

// inNeighbours looks for a complete entry in the text of /proc/net/arp.
func inNeighbours(table, address string) bool {
	for line := range strings.Lines(table) {
		f := strings.Fields(line)
		if len(f) < 6 || f[0] != address {
			continue
		}
		flags, err := strconv.ParseUint(strings.TrimPrefix(f[2], "0x"), 16, 32)
		if err == nil && flags&2 != 0 { // ATF_COM
			return true
		}
	}
	return false
}

// testName is a name the server asks for anyway: its updates come from there.
const testName = "ghcr.io"

// namesFound asks systemd-resolved for a name through the name servers of the
// port. alpha-admin itself may talk to the home network only.
func (n *NetworkManager) namesFound(ctx context.Context, device string) (bool, error) {
	// net.InterfaceByName needs netlink, which the unit does not have.
	b, err := os.ReadFile("/sys/class/net/" + device + "/ifindex")
	if err != nil {
		return false, fmt.Errorf("%w: %w", errUnknown, err)
	}
	index, err := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil {
		return false, fmt.Errorf("%w: %w", errUnknown, err)
	}
	const (
		ipv4     = int32(2)       // AF_INET
		onlyDNS  = uint64(1 << 0) // SD_RESOLVED_DNS: no LLMNR
		noCached = uint64(1 << 12)
	)
	err = n.Bus.call(ctx, "org.freedesktop.resolve1", "/org/freedesktop/resolve1", "org.freedesktop.resolve1.Manager.ResolveHostname",
		nil, int32(index), testName, ipv4, onlyDNS|noCached)
	var de *DBusError
	if errors.As(err, &de) {
		switch de.Name {
		case "org.freedesktop.DBus.Error.ServiceUnknown", "org.freedesktop.DBus.Error.NameHasNoOwner",
			"org.freedesktop.DBus.Error.AccessDenied", "org.freedesktop.systemd1.UnitMasked", "org.freedesktop.systemd1.NoSuchUnit":
			return false, fmt.Errorf("%w: %w", errUnknown, err)
		}
	}
	return err == nil, nil
}
