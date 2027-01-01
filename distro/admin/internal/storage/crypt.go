// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Encrypted pools (DIST-063). Every disk of the pool is a LUKS2 volume, and
// btrfs or mdadm lies on the opened volumes: everything above them works as
// without encryption. One key opens all disks of a pool. It is the recovery
// key itself, 256 random bits in letters; the system keeps it in a file on its
// own encrypted disk and opens the pool with it at every start. Who can read
// that file sees the open pool anyway.
//
// A volume is called kpool_<id>_<start of its LUKS UUID>; <id> is the pool's
// for life, its name may change on another computer. The label of the LUKS
// header carries both, so that a pool is recognised while it is locked.

// cryptKey holds the id of an encrypted pool in its mount unit.
const cryptKey = "X-KinoluneCrypt="

// Why an encrypted pool cannot be connected.
const (
	RefuseKeyNeeded = "key_needed"
	RefuseKeyWrong  = "key_wrong"
	// RefuseKeyExposed: the disk of this system is not encrypted, the key
	// would lie on it for everyone to read.
	RefuseKeyExposed = "key_exposed"
)

// luksHeader is what LUKS2 takes at the start of a disk.
const luksHeader = 16 << 20

const keyAlphabet = "cbdefghijklnrtuv" // on every Latin keyboard in the same place

var (
	cryptIDRE    = regexp.MustCompile(`^[0-9a-f]{12}$`)
	cryptLabelRE = regexp.MustCompile(`^kinolune:([a-z][a-z0-9]{0,15}):([0-9a-f]{12})$`)
	luksUUIDRE   = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)
)

// fastHash: the key is random, a slow hash would protect nothing.
var fastHash = []string{"--pbkdf", "pbkdf2", "--pbkdf-force-iterations", "1000"}

// newKey is like the recovery key of the system disk: 8 groups of 8 letters.
func newKey() string {
	b := make([]byte, 32)
	_, _ = rand.Read(b)
	s := make([]byte, 0, 64)
	for _, x := range b {
		s = append(s, keyAlphabet[x>>4], keyAlphabet[x&15])
	}
	return groups(string(s))
}

func groups(s string) string {
	var out []string
	for i := 0; i < len(s); i += 8 {
		out = append(out, s[i:i+8])
	}
	return strings.Join(out, "-")
}

// ParseKey reads a key as a person types it.
func ParseKey(s string) (string, bool) {
	s = strings.Map(func(r rune) rune {
		if r == '-' || r == ' ' || r == '\n' || r == '\r' || r == '\t' {
			return -1
		}
		return r
	}, strings.ToLower(s))
	if len(s) != 64 || strings.Trim(s, keyAlphabet) != "" {
		return "", false
	}
	return groups(s), true
}

// CanEncrypt: the disk of this system is encrypted, so keys may lie on it.
func (p Paths) CanEncrypt() bool {
	if p.Keys == "" {
		return false
	}
	_, err := os.Stat(filepath.Join(p.Keys, "kinolune-root.key"))
	return err == nil
}

func (p Paths) keyFile(id string) string { return filepath.Join(p.Keys, "kinolune-pool-"+id+".key") }

func (p Paths) writeKey(id, key string) error {
	if err := os.MkdirAll(p.Keys, 0o700); err != nil {
		return err
	}
	tmp := p.keyFile(id) + ".new"
	_ = os.Remove(tmp)
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	_, err = f.WriteString(key) // no newline: it would belong to the key
	if err = errors.Join(err, f.Sync(), f.Close()); err != nil {
		return err
	}
	return renameSynced(tmp, p.keyFile(id))
}

// renameSynced puts a written file in its place, and there it is after a power
// cut too: without the folder on the disk the old file comes back. A pool whose
// crypttab forgets the newest disk starts without that disk.
func renameSynced(tmp, path string) error {
	if err := os.Rename(tmp, path); err != nil {
		return err
	}
	d, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	return errors.Join(d.Sync(), d.Close())
}

// volume of an encrypted pool, as /etc/crypttab names it.
type volume struct{ Name, UUID string }

func volumeName(id, uuid string) string { return "kpool_" + id + "_" + uuid[:8] }

// volumes of the pool id.
func (p Paths) volumes(id string) []volume {
	if id == "" || p.Crypttab == "" {
		return nil
	}
	data, _ := os.ReadFile(p.Crypttab)
	var out []volume
	for _, l := range strings.Split(string(data), "\n") {
		f := strings.Fields(l)
		if len(f) > 1 && strings.HasPrefix(f[0], "kpool_"+id+"_") {
			out = append(out, volume{f[0], strings.TrimPrefix(f[1], "UUID=")})
		}
	}
	return out
}

// editCrypttab takes out the lines of the volumes and adds new ones.
func (p Paths) editCrypttab(out []string, add ...string) error {
	data, err := os.ReadFile(p.Crypttab)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	var lines []string
	for _, l := range strings.Split(strings.TrimRight(string(data), "\n"), "\n") {
		if f := strings.Fields(l); l != "" && (len(f) == 0 || !slices.Contains(out, f[0])) {
			lines = append(lines, l)
		}
	}
	text := strings.Join(append(lines, add...), "\n") + "\n"
	tmp := p.Crypttab + ".new"
	if err := os.WriteFile(tmp, []byte(text), 0o600); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0o600); err != nil {
		return err
	}
	f, err := os.Open(tmp)
	if err != nil {
		return err
	}
	if err := errors.Join(f.Sync(), f.Close()); err != nil {
		return err
	}
	return renameSynced(tmp, p.Crypttab)
}

func (c *Creator) cryptsetup(ctx context.Context, args ...string) (string, error) {
	out, err := c.Run.Run(ctx, "", "cryptsetup", args...)
	if err != nil {
		return out, fmt.Errorf("cryptsetup %s: %w: %s", args[0], err, strings.TrimSpace(out))
	}
	return out, nil
}

// openVolume opens the disk dev and sees to it that every start does.
func (c *Creator) openVolume(ctx context.Context, id, dev string) (string, error) {
	out, err := c.cryptsetup(ctx, "luksUUID", dev)
	uuid := strings.TrimSpace(out)
	if err != nil {
		return "", err
	}
	if !luksUUIDRE.MatchString(uuid) {
		return "", fmt.Errorf("%s has no LUKS UUID", dev)
	}
	name := volumeName(id, uuid)
	// An SSD must learn which blocks are free, or it gets slow.
	if _, err := c.cryptsetup(ctx, "open", "--type", "luks2", "--allow-discards", "--persistent", "--key-file", c.Paths.keyFile(id), dev, name); err != nil {
		return "", err
	}
	at := filepath.Join(c.Paths.Mapper, name)
	line := fmt.Sprintf("%s UUID=%s %s luks,nofail,discard", name, uuid, c.Paths.keyFile(id))
	if err := c.Paths.editCrypttab([]string{name}, line); err != nil {
		_, _ = c.cryptsetup(ctx, "close", name)
		return "", err
	}
	return at, nil
}

// encrypt makes volumes of disks for the pool id and opens them. What is
// returned stands in for the disks from here on.
func (c *Creator) encrypt(ctx context.Context, pool, id string, disks []Disk) (out []Disk, err error) {
	defer func() {
		if err != nil {
			c.forgetVolumes(context.WithoutCancel(ctx), id, out)
			out = nil
		}
	}()
	label := "kinolune:" + pool + ":" + id
	for _, d := range disks {
		if o, err := c.Run.Run(ctx, "", "wipefs", "-a", d.Path); err != nil {
			return out, fmt.Errorf("wipefs %s: %w: %s", d.Path, err, strings.TrimSpace(o))
		}
		args := append([]string{"luksFormat", "--batch-mode", "--type", "luks2", "--label", label}, fastHash...)
		if _, err := c.cryptsetup(ctx, append(args, "--key-file", c.Paths.keyFile(id), d.Path)...); err != nil {
			return out, err
		}
		at, err := c.openVolume(ctx, id, d.Path)
		if err != nil {
			return out, err
		}
		v := Disk{Path: at, Size: d.Size - min(d.Size, luksHeader), Copies: d.Copies}
		out = append(out, v)
		size, err := c.Run.Run(ctx, "", "blockdev", "--getsize64", at)
		if n, e := strconv.ParseUint(strings.TrimSpace(size), 10, 64); err == nil && e == nil {
			out[len(out)-1].Size = n
		}
	}
	if o, err := c.Run.Run(ctx, "", "systemctl", "daemon-reload"); err != nil {
		return out, fmt.Errorf("systemctl daemon-reload: %w: %s", err, strings.TrimSpace(o))
	}
	return out, nil
}

// forgetVolumes closes the volumes at disks; nothing opens them any more.
func (c *Creator) forgetVolumes(ctx context.Context, id string, disks []Disk) {
	if id == "" || len(disks) == 0 {
		return
	}
	var names []string
	for _, d := range disks {
		name := filepath.Base(d.Path)
		names = append(names, name)
		_, _ = c.cryptsetup(ctx, "close", "--deferred", name)
	}
	_ = c.Paths.editCrypttab(names)
	_, _ = c.Run.Run(ctx, "", "systemctl", "daemon-reload")
}

// newDisk makes a disk ready to join the pool x: empty, or a volume of it.
func (c *Creator) newDisk(ctx context.Context, x Pool, d Disk) (Disk, error) {
	if x.System && x.Encrypted {
		return d, &RefusedError{RefuseSystemOpen}
	}
	if x.Crypt == "" {
		if out, err := c.Run.Run(ctx, "", "wipefs", "-a", d.Path); err != nil {
			return d, fmt.Errorf("wipefs -a %s: %w: %s", d.Path, err, strings.TrimSpace(out))
		}
		return d, nil
	}
	out, err := c.encrypt(ctx, x.Name, x.Crypt, []Disk{d})
	if err != nil {
		return d, err
	}
	return out[0], nil
}

// --- a pool from another computer ------------------------------------------------------------

// unlock opens the disks of a locked pool with c.Key, or with the key that
// this system still has. When it fails everything is as before.
func (c *Creator) unlock(ctx context.Context, f Found) (opened []Disk, err error) {
	id := f.crypt
	had, _ := os.ReadFile(c.Paths.keyFile(id))
	key := string(had)
	if c.Key != "" {
		k, ok := ParseKey(c.Key)
		if !ok {
			return nil, &RefusedError{RefuseKeyWrong}
		}
		key = k
	}
	switch {
	case key == "":
		return nil, &RefusedError{RefuseKeyNeeded}
	case !c.Paths.CanEncrypt() && !c.Exposed:
		return nil, &RefusedError{RefuseKeyExposed}
	}
	defer func() {
		if err != nil {
			c.forgetVolumes(context.WithoutCancel(ctx), id, opened)
			if len(had) == 0 {
				_ = os.Remove(c.Paths.keyFile(id))
			} else if key != string(had) {
				_ = c.Paths.writeKey(id, string(had))
			}
		}
	}()
	if key != string(had) {
		if err := c.Paths.writeKey(id, key); err != nil {
			return nil, err
		}
	}
	// A disk that was replaced long ago may be here with an older key: the key
	// has to open one disk, and the pool itself says if too few are left.
	for _, d := range f.Disks {
		if _, err := c.cryptsetup(ctx, "open", "--test-passphrase", "--type", "luks2", "--key-file", c.Paths.keyFile(id), d.Device); err != nil {
			continue
		}
		at, err := c.openVolume(ctx, id, d.Device)
		if err != nil {
			return opened, err
		}
		opened = append(opened, Disk{Path: at, Size: d.Size})
	}
	if len(opened) == 0 {
		return nil, &RefusedError{RefuseKeyWrong}
	}
	// Its volumes, or an array on them, have to be known by what is in them.
	_, _ = c.Run.Run(ctx, "", "udevadm", "settle", "--timeout=10")
	return opened, nil
}

// --- the key -------------------------------------------------------------------------------------

// NewKey gives the pool another recovery key. The old one stops working on
// every disk of the pool, so all of them have to be here.
func (c *Creator) NewKey(ctx context.Context, pool string) (string, error) {
	x := info(c.Paths, pool)
	if x.Crypt == "" {
		return "", fmt.Errorf("the pool %q is not encrypted", pool)
	}
	h := Status(ctx, c.Run, c.Paths, pool, c.Exists)
	switch {
	case h.State == HealthRebuilding, h.State == HealthChanging:
		return "", &RefusedError{RefuseBusy}
	case h.State != HealthOK && h.State != HealthChecking:
		return "", &RefusedError{RefuseDegraded}
	}
	old, file := c.Paths.keyFile(x.Crypt), c.Paths.keyFile(x.Crypt)+".next"
	key := newKey()
	_ = os.Remove(file)
	if err := os.WriteFile(file, []byte(key), 0o600); err != nil {
		return "", err
	}
	defer os.Remove(file)
	var disks []string
	for _, v := range c.Paths.volumes(x.Crypt) {
		dev := Backing(filepath.Join(c.Paths.Mapper, v.Name))
		if dev == "" {
			return "", &RefusedError{RefuseDegraded}
		}
		disks = append(disks, dev)
	}
	// First the new key everywhere, then the file, then the old one goes: at
	// any moment the system can open every disk.
	for i, d := range disks {
		args := append([]string{"luksAddKey", "--batch-mode"}, fastHash...)
		if _, err := c.cryptsetup(ctx, append(args, "--key-file", old, d, file)...); err != nil {
			for _, d := range disks[:i] {
				_, _ = c.cryptsetup(context.WithoutCancel(ctx), "luksRemoveKey", "--batch-mode", d, file)
			}
			return "", err
		}
	}
	was, err := os.ReadFile(old)
	if err != nil {
		return "", err
	}
	if err := c.Paths.writeKey(x.Crypt, key); err != nil {
		return "", err
	}
	if err := os.WriteFile(file, was, 0o600); err != nil {
		return "", err
	}
	var errs []error
	for _, d := range disks {
		_, err := c.cryptsetup(ctx, "luksRemoveKey", "--batch-mode", d, file)
		errs = append(errs, err)
	}
	if err := errors.Join(errs...); err != nil {
		// The new key works; the old one, too, on some disk.
		return key, fmt.Errorf("%w: %w", ErrOldKey, err)
	}
	return key, nil
}

// ErrOldKey: there is a new key, but the old one still opens a disk.
var ErrOldKey = errors.New("the old key still opens a disk of the pool")

// --- what goes wrong with disks ----------------------------------------------------------------------

var sysBlock = "/sys/block"

// Backing is the disk under an opened volume (/dev/mapper/kpool_…, /dev/dm-3),
// "" when it was pulled out, and any other device itself.
func Backing(dev string) string {
	base := filepath.Base(dev)
	if !strings.HasPrefix(base, "dm-") {
		if filepath.Base(filepath.Dir(dev)) != "mapper" {
			return dev
		}
		real, err := filepath.EvalSymlinks(dev)
		if err != nil {
			return ""
		}
		base = filepath.Base(real)
	}
	under, _ := filepath.Glob(filepath.Join(sysBlock, base, "slaves", "*"))
	for _, u := range under {
		if _, err := os.Stat(u); err == nil {
			return "/dev/" + filepath.Base(u)
		}
	}
	return ""
}

// Physical names the disks in h, not the volumes on them: people know those.
func Physical(h Health) Health {
	h.Members, h.Old = slices.Clone(h.Members), slices.Clone(h.Old)
	for i := range h.Members {
		h.Members[i].Device = Backing(h.Members[i].Device)
	}
	for i := range h.Old {
		h.Old[i].Device = Backing(h.Old[i].Device)
	}
	return h
}

// strangers are the volumes that are not among the used devices of their pool,
// and those of them that are open. While a disk may be joining, only the ones
// with something on them count.
func strangers(p Paths, vs []volume, used []string, full map[string]bool, joining bool) (gone, open []Disk) {
	for _, v := range vs {
		d := Disk{Path: filepath.Join(p.Mapper, v.Name)}
		real, err := filepath.EvalSymlinks(d.Path)
		if err == nil && slices.Contains(used, real) || joining && !full[v.Name] {
			continue
		}
		gone = append(gone, d)
		if err == nil {
			open = append(open, d)
		}
	}
	return gone, open
}

// tidyVolumes opens a disk that came too late for the start, and closes one
// that was replaced or taken out of its pool.
func tidyVolumes(ctx context.Context, run Runner, p Paths, x Pool) {
	vs := p.volumes(x.Crypt)
	for _, v := range vs {
		if _, err := os.Stat(filepath.Join(p.Mapper, v.Name)); err == nil {
			continue
		}
		if _, err := os.Stat(filepath.Join(p.ByUUID, v.UUID)); err == nil {
			_, _ = run.Run(ctx, "", "systemctl", "start", "systemd-cryptsetup@"+v.Name+".service")
		}
	}
	fi, err := os.Stat(p.Crypttab)
	if len(vs) == 0 || err != nil {
		return
	}
	// A disk that is joining at this moment does not belong to the pool yet, and
	// it has just been written into crypttab. The helper has six minutes for it.
	// It is empty until the pool takes it; one that had something on it before
	// the look at the pool and is not in it is a replaced one that came back.
	// That one is let go at once: somebody wants to use it.
	joining := time.Since(fi.ModTime()) < 15*time.Minute
	content := func(at string) string {
		out, _ := run.Run(ctx, "", "blkid", "-p", "-s", "TYPE", "-o", "value", at)
		return strings.TrimSpace(out)
	}
	full := map[string]bool{}
	if joining {
		for _, v := range vs {
			full[v.Name] = content(filepath.Join(p.Mapper, v.Name)) != ""
		}
		if !slices.ContainsFunc(vs, func(v volume) bool { return full[v.Name] }) {
			return
		}
	}
	h := status(ctx, run, p, x.Name, nil)
	if _, _, mounted := Usage(filepath.Join(p.Pools, x.Name)); !mounted || h.State != HealthOK || LoadChange(p, x) != nil {
		return
	}
	var used []string
	for _, m := range h.Members {
		real, err := filepath.EvalSymlinks(m.Device)
		if err != nil {
			return
		}
		used = append(used, real)
	}
	c := &Creator{Run: run, Paths: p}
	gone, backed := strangers(p, vs, used, full, joining)
	if len(gone) == 0 || len(gone) == len(vs) {
		return
	}
	var empty []string
	for _, d := range backed {
		if dev := Backing(d.Path); dev != "" && content(d.Path) == "" {
			empty = append(empty, dev)
		}
	}
	c.forgetVolumes(ctx, x.Crypt, gone)
	// Nothing of the pool is left on them. With its header such a disk would
	// still pass for one of the pool, and with a key that is no longer good.
	for _, dev := range empty {
		if _, err := c.cryptsetup(ctx, "luksErase", "--batch-mode", dev); err == nil {
			_, _ = run.Run(ctx, "", "wipefs", "-a", dev)
		}
	}
}

func newCryptID() string {
	var b [6]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}
