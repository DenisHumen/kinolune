// SPDX-License-Identifier: MPL-2.0

package install

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// Encryption of the system disk (DIST-022): LUKS2 on the root and on the data
// partition. Three keys open the root: the TPM of this computer (at every
// start, bound to PCR 7), the recovery key (shown once), and a random key in a
// file on the encrypted root itself. With the file the installed system opens
// the data partition and renews what the TPM holds after a firmware update
// (rootfs/usr/libexec/alpha/kinolune-disk-key).

// Names of the opened volumes, here and in the installed system.
const (
	CryptRoot = "kinolune-root"
	CryptData = "kinolune-data"
)

// KeyDir holds the key files in the installed system: <volume>.key, for root alone.
const KeyDir = "/etc/cryptsetup-keys.d"

// recoverySlot is the key slot of the recovery key: the key file is in slot 0.
// kinolune-disk-key replaces it by this number on the data partition.
const recoverySlot = "1"

// ErrNoTPM: encryption was asked for on a computer that cannot open the disk by itself.
var ErrNoTPM = errors.New("disk.encrypt needs a TPM 2.0: this computer has none, or it is turned off in the UEFI settings")

// TPM2 reports whether the computer has a working TPM 2.0. root is "/".
func TPM2(root string) bool {
	b, err := os.ReadFile(filepath.Join(root, "sys", "class", "tpm", "tpm0", "tpm_version_major"))
	return err == nil && strings.TrimSpace(string(b)) == "2"
}

// recoveryRe is what systemd-cryptenroll prints: 256 bits in letters that are
// in the same place on every Latin keyboard.
var recoveryRe = regexp.MustCompile(`^([cbdefghijklnrtuv]{8}-){7}[cbdefghijklnrtuv]{8}$`)

// The keys are random, so there is nothing for a slow hash to protect.
var fastHash = []string{"--pbkdf", "pbkdf2", "--pbkdf-force-iterations", "1000"}

func (in *Installer) keyFile() string { return filepath.Join(in.WorkDir, "disk.key") }

func (in *Installer) luksFormat(p Part) Cmd {
	args := append([]string{"luksFormat", "--batch-mode", "--type", "luks2", "--label", p.Crypt}, fastHash...)
	return Cmd{Name: "cryptsetup", Args: append(args, "--key-file", in.keyFile(), p.Device)}
}

// luksOpen: an SSD must learn which blocks are free, or it gets slow.
func (in *Installer) luksOpen(p Part) Cmd {
	return Cmd{Name: "cryptsetup", Args: []string{"open", "--type", "luks2", "--allow-discards", "--persistent",
		"--key-file", in.keyFile(), p.Device, p.Crypt}}
}

// encrypt makes and opens the volumes, and gives them their keys. It runs
// before the system is copied: a TPM that refuses is noticed at once.
func (in *Installer) encrypt(ctx context.Context) error {
	key := make([]byte, 64)
	if _, err := rand.Read(key); err != nil {
		return err
	}
	_ = os.Remove(in.keyFile())
	if err := os.MkdirAll(in.WorkDir, 0o755); err != nil {
		return err
	}
	if err := os.WriteFile(in.keyFile(), key, 0o600); err != nil {
		return err
	}
	in.luksUUID = map[string]string{}
	for _, p := range in.Layout.Parts {
		if p.Crypt == "" {
			continue
		}
		in.step("Encrypting %s (%s)", p.Device, p.Label)
		in.closeVolume(ctx, p.Crypt) // of an installation that failed before
		for _, c := range []Cmd{{Name: "wipefs", Args: []string{"--all", "--force", p.Device}}, in.luksFormat(p), in.luksOpen(p)} {
			if _, err := in.Runner.Run(ctx, c); err != nil {
				return err
			}
		}
		uuid, err := in.blkUUID(ctx, p.Device)
		if err != nil {
			return err
		}
		in.luksUUID[p.Label] = uuid
		if p.Label == LabelRoot {
			out, err := in.run(ctx, "systemd-cryptenroll", "--unlock-key-file="+in.keyFile(), "--recovery-key", p.Device)
			if err != nil {
				return err
			}
			if in.RecoveryKey = strings.TrimSpace(string(out)); !recoveryRe.MatchString(in.RecoveryKey) {
				in.RecoveryKey = ""
				return errors.New("systemd-cryptenroll gave no recovery key")
			}
			in.step("The TPM of this computer gets a key")
			if _, err := in.run(ctx, "systemd-cryptenroll", "--unlock-key-file="+in.keyFile(),
				"--tpm2-device=auto", "--tpm2-pcrs=7", p.Device); err != nil {
				return err
			}
		} else {
			// One recovery key for the whole disk.
			args := append([]string{"luksAddKey", "--batch-mode"}, fastHash...)
			args = append(args, "--key-file", in.keyFile(), "--new-key-slot", recoverySlot, p.Device, "-")
			if _, err := in.Runner.Run(ctx, Cmd{Name: "cryptsetup", Args: args, Stdin: in.RecoveryKey, SecretStdin: true}); err != nil {
				return err
			}
		}
		in.unitDone(StepFormat, p.Crypt)
	}
	return nil
}

// closeVolume closes a volume if it is open.
func (in *Installer) closeVolume(ctx context.Context, name string) {
	if _, err := os.Stat("/dev/mapper/" + name); err == nil {
		_, _ = in.run(ctx, "cryptsetup", "close", "--deferred", name)
	}
}

// closeVolumes ends the work with the encrypted disk.
func (in *Installer) closeVolumes(ctx context.Context) {
	for _, p := range in.Layout.Parts {
		if p.Crypt != "" {
			in.closeVolume(ctx, p.Crypt)
		}
	}
	_ = os.Remove(in.keyFile())
}

// cryptArgs tell the initramfs of the installed system what to open and how.
// tries=0: the recovery key is long, nobody types it right every time.
func (in *Installer) cryptArgs() []string {
	root, _ := in.Layout.Part(LabelRoot)
	if root.Crypt == "" {
		return nil
	}
	uuid := in.luksUUID[LabelRoot]
	if uuid == "" {
		uuid = "UUID" // the plan, before anything is written
	}
	return []string{"--karg", "rd.luks.name=" + uuid + "=" + root.Crypt,
		"--karg", "rd.luks.options=" + uuid + "=tpm2-device=auto,tries=0"}
}

// writeKeys puts the key files and /etc/crypttab into the installed system.
// Returns the files to relabel.
func (in *Installer) writeKeys(deploy string) ([]string, error) {
	key, err := os.ReadFile(in.keyFile())
	if err != nil {
		return nil, err
	}
	dir := filepath.Join(deploy, KeyDir)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return nil, err
	}
	tab := ""
	for _, p := range in.Layout.Parts {
		if p.Crypt == "" {
			continue
		}
		if err := os.WriteFile(filepath.Join(dir, p.Crypt+".key"), key, 0o600); err != nil {
			return nil, err
		}
		if p.Label != LabelRoot { // the root is opened by the kernel arguments
			tab += fmt.Sprintf("%s UUID=%s %s luks,nofail\n", p.Crypt, in.luksUUID[p.Label], KeyDir+"/"+p.Crypt+".key")
		}
	}
	out := []string{dir}
	if tab != "" {
		f := filepath.Join(deploy, "etc", "crypttab")
		if err := appendFile(f, "# Kinolune OS installer (DIST-022)\n"+tab, 0o600); err != nil {
			return nil, err
		}
		out = append(out, f)
	}
	return out, nil
}
