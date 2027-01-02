// SPDX-License-Identifier: MPL-2.0

package client

import (
	"cmp"
	"strings"
	"time"
)

// The parts of the API answers the screens show. The names are checked
// against answers recorded from the real server (testdata/api, written by
// distro/admin/internal/server TestConsoleFixtures).

// Session is the answer to a log-in.
type Session struct {
	User string `json:"user"`
	CSRF string `json:"csrf_token"`
}

// Info is known before the log-in.
type Info struct {
	Hostname  string `json:"hostname"`
	OSVersion string `json:"os_version"`
	// Language of the server, as in its web control ("" if unknown).
	Language string `json:"language"`
}

// System is the state of the machine.
type System struct {
	Hostname  string     `json:"hostname"`
	OSVersion string     `json:"os_version"`
	Uptime    int64      `json:"uptime_seconds"`
	Load      [3]float64 `json:"load"`
	CPUs      int        `json:"cpus"`
	MemTotal  uint64     `json:"memory_total"`
	MemFree   uint64     `json:"memory_available"`
}

// History is the load of the last hour.
type History struct {
	Points []struct {
		CPU float64 `json:"cpu"`
	} `json:"points"`
}

// Notices are the messages of the system.
type Notices struct {
	Notices []Notice `json:"notices"`
}

// Notice is one message.
type Notice struct {
	ID     string            `json:"id"`
	Code   string            `json:"code"`
	Level  string            `json:"level"`
	Params map[string]string `json:"params"`
	Last   time.Time         `json:"last"`
	Read   bool              `json:"read"`
}

// Storage is the pools and the disks a new pool may take.
type Storage struct {
	Goals []string    `json:"goals"`
	Pools []Pool      `json:"pools"`
	Disks []Candidate `json:"disks"`
	// Archives are the media archives (DIST-023).
	Archives []Archive `json:"archives"`
	// CanEncrypt: a new pool may be encrypted, its key has a safe place (DIST-063).
	CanEncrypt bool `json:"can_encrypt"`
}

// Archive is a media archive: disks with files and one that protects them.
type Archive struct {
	Name     string        `json:"name"`
	Title    string        `json:"title"`
	State    string        `json:"state"`
	Size     uint64        `json:"size"`
	Free     uint64        `json:"free"`
	Job      string        `json:"job"`
	Progress float64       `json:"progress"`
	Disks    []ArchiveDisk `json:"disks"`
	Last     struct {
		LastSync  time.Time `json:"last_sync"`
		LastCheck time.Time `json:"last_check"`
		Held      int       `json:"held"`
		Errors    int       `json:"errors"`
		Broken    int       `json:"broken"`
		Error     string    `json:"error"`
		Restore   string    `json:"restore"`
		Lost      int       `json:"lost"`
	} `json:"last"`
}

// Label is what people call the archive.
func (a Archive) Label() string { return cmp.Or(a.Title, a.Name) }

// ArchiveDisk is a disk of an archive; the slot "parity" protects the others.
type ArchiveDisk struct {
	Slot   string `json:"slot"`
	UUID   string `json:"uuid"`
	Device string `json:"device"`
	Size   uint64 `json:"size"`
	Free   uint64 `json:"free"`
	State  string `json:"state"`
}

// Pool is a storage pool.
type Pool struct {
	Name   string `json:"name"`
	Title  string `json:"title"`
	Layout string `json:"layout"`
	UUID   string `json:"uuid"`
	// Encrypted: its disks are (DIST-063).
	Encrypted bool `json:"encrypted"`
	// System: it is a part of the system disk (DIST-077).
	System  bool        `json:"system"`
	Mounted bool        `json:"mounted"`
	Size    uint64      `json:"size"`
	Free    uint64      `json:"free"`
	Health  *PoolHealth `json:"health"`
}

// Label is what people call the pool (DIST-046).
func (p Pool) Label() string { return cmp.Or(p.Title, p.Name) }

// PoolChange is a change of the disks or the protection of a pool (DIST-046).
type PoolChange struct {
	Phase    string  `json:"phase"`
	Back     bool    `json:"back"`
	Progress float64 `json:"progress"`
	Error    string  `json:"error"`
}

// PoolHealth is the state of a pool and its disks.
type PoolHealth struct {
	State   string   `json:"state"`
	Rebuild float64  `json:"rebuild"`
	Members []Member `json:"members"`
	// Interrupted: the last replacement of a disk was cut off (BUG-396).
	Interrupted bool `json:"interrupted"`
	// OneCopy: part of the pool lies on one disk only (BUG-396).
	OneCopy bool `json:"one_copy"`
	// Change is under way or has stopped (DIST-046).
	Change *PoolChange `json:"change"`
	// FolderAway: the pool is mounted, its media folder is not (BUG-396).
	FolderAway bool `json:"folder_away"`
	// ReadOnly: a disk is missing, files can only be read (BUG-421).
	ReadOnly bool `json:"read_only"`
	// Problem: why the pool is not mounted, or its check failed (BUG-396).
	Problem string `json:"problem"`
	// Old: replaced disks that are still in the machine (BUG-396).
	Old []OldDisk `json:"old_disks"`
}

// OldDisk is a disk that was replaced and can be taken out.
type OldDisk struct {
	Device string `json:"device"`
	Model  string `json:"model"`
	Serial string `json:"serial"`
	Size   uint64 `json:"size"`
}

// Member is a disk of a pool.
type Member struct {
	Device string `json:"device"`
	Devid  int    `json:"devid"`
	State  string `json:"state"`
	Errors int    `json:"errors"`
}

// Candidate is a disk a new pool may take.
type Candidate struct {
	ID      string `json:"id"`
	Device  string `json:"device"`
	Model   string `json:"model"`
	Size    uint64 `json:"size"`
	HasData bool   `json:"has_data"`
	// Copies: it was formatted for backup copies (DIST-027); the server erases
	// it only when the request says erase_copies.
	Copies bool   `json:"copies"`
	Health Health `json:"health"`
}

// PlanAnswer is what a goal gives on the chosen disks.
type PlanAnswer struct {
	Plan struct {
		Goal      string `json:"goal"`
		Capacity  uint64 `json:"capacity"`
		Tolerates int    `json:"tolerates"`
	} `json:"plan"`
	Layout string `json:"layout"`
}

// Disks are the drives of the machine.
type Disks struct {
	Drives []Drive `json:"drives"`
}

// Drive is a disk.
type Drive struct {
	ID        string   `json:"id"`
	Vendor    string   `json:"vendor"`
	Model     string   `json:"model"`
	Serial    string   `json:"serial"`
	Size      uint64   `json:"size"`
	Bus       string   `json:"bus"`
	Removable bool     `json:"removable"`
	Rotation  int      `json:"rotation_rpm"`
	Health    Health   `json:"health"`
	Blocks    []Block  `json:"blocks"`
	System    bool     `json:"system"`
	Devices   []string `json:"devices"`
}

// Health is the SMART state of a drive.
type Health struct {
	Status     string   `json:"status"`
	Temp       *float64 `json:"temperature_c"`
	Hours      *uint64  `json:"power_on_hours"`
	BadSectors *int64   `json:"bad_sectors"`
	Problems   []string `json:"problems"`
}

// Block is a partition or a whole disk with a file system.
type Block struct {
	Device      string   `json:"device"`
	Size        uint64   `json:"size"`
	Usage       string   `json:"usage"`
	FSType      string   `json:"fs_type"`
	Label       string   `json:"label"`
	UUID        string   `json:"uuid"`
	MountPoints []string `json:"mount_points"`
	Mountable   bool     `json:"mountable"`
	Unmountable bool     `json:"unmountable"`
}

// Sharing is the shared folders.
type Sharing struct {
	MediaGuestRead bool    `json:"media_guest_read"`
	TimeMachine    bool    `json:"time_machine"`
	Shares         []Share `json:"shares"`
}

// Share is one shared folder.
type Share struct {
	Name string `json:"name"`
}

// Services are the units the admin manages.
type Services struct {
	Services []Service `json:"services"`
}

// Service is one unit.
type Service struct {
	Name          string     `json:"name"`
	Title         string     `json:"title"`
	Restartable   bool       `json:"restartable"`
	LoadState     string     `json:"load_state"`
	ActiveState   string     `json:"active_state"`
	UnitFileState string     `json:"unit_file_state"`
	Since         *time.Time `json:"since"`
	Restarts      int        `json:"restarts"`
	Result        string     `json:"result"`
}

// Journal is the last lines of a unit's log.
type Journal struct {
	Entries []Entry `json:"entries"`
}

// Entry is a line of the log.
type Entry struct {
	Time     time.Time `json:"time"`
	Priority int       `json:"priority"`
	Message  string    `json:"message"`
}

// Network is the state of the network.
type Network struct {
	Connectivity string         `json:"connectivity"`
	Wireless     bool           `json:"wireless_enabled"`
	WirelessHW   bool           `json:"wireless_hardware_enabled"`
	Devices      []NetDevice    `json:"devices"`
	Change       *AddressChange `json:"address_change"`
}

// AddressChange is a new address of the server on trial, or how the last
// trial ended.
type AddressChange struct {
	UUID     string `json:"uuid"`
	Device   string `json:"device"`
	State    string `json:"state"`
	Method   string `json:"method"`
	Address  string `json:"address"`
	Previous string `json:"previous"`
	Ready    bool   `json:"ready"`
	Expires  int    `json:"expires_in"`
	// Checks: does the router answer, are names found.
	Checks []struct {
		What    string `json:"what"`
		Address string `json:"address"`
		State   string `json:"state"`
	} `json:"checks"`
}

// Pending tells that the trial is not over.
func (c *AddressChange) Pending() bool {
	return c != nil && (c.State == "applying" || c.State == "waiting")
}

// Works tells that everything the server could check answers.
func (c *AddressChange) Works() bool {
	for _, x := range c.Checks {
		if x.State != "ok" {
			return false
		}
	}
	return c.Ready
}

// IPv4 are the saved IPv4 settings of a network.
type IPv4 struct {
	Method  string   `json:"method"`
	Address string   `json:"address"`
	Prefix  int      `json:"prefix"`
	Gateway string   `json:"gateway"`
	DNS     []string `json:"dns"`
	// Extra are the other fixed addresses, which stay ("address/prefix").
	Extra []string `json:"extra"`
}

// NetDevice is a network port.
type NetDevice struct {
	Interface string   `json:"interface"`
	Type      string   `json:"type"`
	State     string   `json:"state"`
	IPv4      []string `json:"ipv4"`
	Gateway   string   `json:"gateway4"`
	DNS       []string `json:"dns4"`
}

// Connections are the saved networks.
type Connections struct {
	Connections []Connection `json:"connections"`
}

// Connection is a saved network.
type Connection struct {
	UUID   string `json:"uuid"`
	ID     string `json:"id"`
	Type   string `json:"type"`
	Method string `json:"ipv4_method"`
	V6     string `json:"ipv6_method"`
	IPv4   IPv4   `json:"ipv4"`
	Edit   bool   `json:"address_editable"`
	Active bool   `json:"active"`
	Device string `json:"device"`
	// Controller is the bridge or bond the port belongs to.
	Controller string `json:"controller"`
}

// Firewall is what the home network may reach.
type Firewall struct {
	Running  bool      `json:"running"`
	Openings []Opening `json:"openings"`
}

// Opening is one service behind the firewall.
type Opening struct {
	Name     string   `json:"name"`
	Title    string   `json:"title"`
	Services []string `json:"services"`
	Ports    []string `json:"ports"`
	Open     bool     `json:"open"`
}

// SSH is the SSH server.
type SSH struct {
	Enabled  bool `json:"enabled"`
	Active   bool `json:"active"`
	Keys     int  `json:"authorized_keys"`
	PortOpen bool `json:"port_open"`
}

// Users are the accounts.
type Users struct {
	Users []User `json:"users"`
}

// User is an account.
type User struct {
	Name     string `json:"name"`
	FullName string `json:"full_name"`
	Admin    bool   `json:"admin"`
	NAS      bool   `json:"nas"`
	Samba    bool   `json:"samba"`
}

// Inhibitor is work that a reboot would break.
type Inhibitor struct {
	What string `json:"what"`
	Who  string `json:"who"`
	Why  string `json:"why"`
	Mode string `json:"mode"`
}

// Update is the state of alpha-updated.
type Update struct {
	OSVersion      string      `json:"os_version"`
	Booted         *Deployment `json:"booted"`
	Staged         *Deployment `json:"staged"`
	Rollback       *Deployment `json:"rollback"`
	RollbackQueued bool        `json:"rollback_queued"`
	Update         struct {
		State          string      `json:"state"`
		CurrentVersion string      `json:"current_version"`
		Available      *Deployment `json:"available"`
		// Failed: the available version was here before and did not hold.
		Failed bool `json:"failed"`
		// Older is the version of the channel when it is older than ours.
		Older        *Deployment `json:"older"`
		PendingApply bool        `json:"pending_apply"`
		LastCheck    *time.Time  `json:"last_check"`
		Operation    *struct {
			Kind      string    `json:"kind"`
			StartedAt time.Time `json:"started_at"`
		} `json:"operation"`
		LastError *struct {
			Op      string `json:"op"`
			Message string `json:"message"`
			// Code and Version: what the agent says to the person, the
			// screens translate it ("upd.err." + Code).
			Code    string `json:"code"`
			Version string `json:"version"`
		} `json:"last_error"`
		Rollout *struct {
			Notes map[string]string `json:"notes"`
			Size  uint64            `json:"size"`
		} `json:"rollout"`
	} `json:"update"`
	LastApply *struct {
		Version string    `json:"version"`
		At      time.Time `json:"at"`
		Result  string    `json:"result"`
	} `json:"last_apply"`
	Settings   UpdateSettings `json:"settings"`
	NextWindow *time.Time     `json:"next_window"`
}

// Release is the version for people, the part of "0.1.0-alpha.1+45.20261230.1700"
// before "+"; what follows is the build (distro/scripts/os-version.sh). An older
// image has the build alone: then it is the name.
func Release(v string) string {
	release, _, _ := strings.Cut(v, "+")
	return release
}

// ShowVersion names one of several builds: "0.1.0-alpha.1 (45.20261230.1700)".
func ShowVersion(v string) string {
	if release, build, ok := strings.Cut(v, "+"); ok {
		return release + " (" + build + ")"
	}
	return v
}

// Deployment is a version of the system.
type Deployment struct {
	Version string `json:"version"`
	Digest  string `json:"digest"`
}

// Name is the version, or the start of the digest when there is none.
func (d *Deployment) Name() string {
	switch {
	case d == nil:
		return ""
	case d.Version != "":
		return ShowVersion(d.Version)
	case len(d.Digest) > 19:
		return d.Digest[:19]
	}
	return d.Digest
}

// UpdateSettings are the settings of alpha-updated.
type UpdateSettings struct {
	Channel string `json:"channel"`
	Auto    string `json:"auto"`
	Window  string `json:"window"`
}
