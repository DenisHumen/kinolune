// SPDX-License-Identifier: MPL-2.0

package install

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const testRecoveryKey = "cbdefghi-jklnrtuv-cbdefghi-jklnrtuv-cbdefghi-jklnrtuv-cbdefghi-vutrnlkj"

const cryptAnswers = `{"version":1,
	"disk":{"path":"/dev/nvme0n1","encrypt":true,"data_partition":true,"root_size_gib":32,"data_pool":"media"},
	"hostname":"nas-test",
	"user":{"name":"admin","password":"correct horse"},
	"network":{"mode":"dhcp"},
	"language":"uk"}`

func lines(cmds []Cmd) []string {
	var out []string
	for _, c := range cmds {
		out = append(out, c.Name+" "+strings.Join(c.Args, " "))
	}
	return out
}

func TestRunEncrypted(t *testing.T) {
	s := newSetup(t, "01-live-usb-nas", cryptAnswers)
	s.in.TPM = func() bool { return true }
	if err := s.in.Run(context.Background()); err != nil {
		t.Fatalf("%v\n%s", err, s.log)
	}
	if s.in.RecoveryKey != testRecoveryKey {
		t.Errorf("recovery key %q", s.in.RecoveryKey)
	}

	// The keys come before any file system, the file systems are on the volumes.
	cmds := lines(s.fake.cmds)
	at := -1
	for _, want := range []string{
		"cryptsetup luksFormat --batch-mode --type luks2 --label kinolune-root",
		"cryptsetup open --type luks2 --allow-discards --persistent",
		"--recovery-key /dev/nvme0n1p3",
		"--tpm2-device=auto --tpm2-pcrs=7 /dev/nvme0n1p3",
		"--label kinolune-data",
		"cryptsetup luksAddKey",
		"-L root /dev/mapper/kinolune-root",
		"-L kinolune-data /dev/mapper/kinolune-data",
	} {
		found := -1
		for i, c := range cmds {
			if i > at && strings.Contains(c, want) {
				found = i
				break
			}
		}
		if found < 0 {
			t.Fatalf("no %q after command %d in\n%s", want, at, strings.Join(cmds, "\n"))
		}
		at = found
	}
	all := strings.Join(cmds, "\n")
	for _, want := range []string{
		"rd.luks.name=uuid-nvme0n1p3=kinolune-root",
		"rd.luks.options=uuid-nvme0n1p3=tpm2-device=auto,tries=0",
	} {
		if !strings.Contains(all, want) {
			t.Errorf("no kernel argument %s", want)
		}
	}

	// The recovery key goes to no log, command line or file.
	if strings.Contains(s.log.String(), testRecoveryKey) || strings.Contains(all, testRecoveryKey) {
		t.Error("the recovery key is in the log or in a command")
	}
	for _, c := range s.fake.cmds {
		if c.Stdin == testRecoveryKey && !c.SecretStdin {
			t.Error("the recovery key is not a secret input")
		}
	}
	_ = filepath.WalkDir(s.in.Root, func(p string, d os.DirEntry, err error) error {
		if err == nil && d.Type().IsRegular() {
			if b, _ := os.ReadFile(p); bytes.Contains(b, []byte(testRecoveryKey)) {
				t.Errorf("the recovery key is in %s", p)
			}
		}
		return nil
	})

	etc := filepath.Join(s.in.Root, "ostree/deploy/default/deploy/0123abcd.0/etc")
	tab, err := os.ReadFile(filepath.Join(etc, "crypttab"))
	if want := "kinolune-data UUID=uuid-nvme0n1p4 /etc/cryptsetup-keys.d/kinolune-data.key luks,nofail\n"; err != nil || !strings.HasSuffix(string(tab), want) {
		t.Errorf("crypttab %q %v", tab, err)
	}
	for _, n := range []string{CryptRoot, CryptData} {
		st, err := os.Stat(filepath.Join(etc, "cryptsetup-keys.d", n+".key"))
		if err != nil || st.Mode().Perm() != 0o600 || st.Size() != 64 {
			t.Errorf("key of %s: %v %v", n, st, err)
		}
	}
	if _, err := os.Stat(s.in.keyFile()); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the key file stays in the installer: %v", err)
	}
}

func TestEncryptNeedsTPM(t *testing.T) {
	s := newSetup(t, "01-live-usb-nas", cryptAnswers)
	s.in.TPM = func() bool { return false }
	if err := s.in.Run(context.Background()); !errors.Is(err, ErrNoTPM) {
		t.Fatalf("got %v", err)
	}
	for _, c := range s.fake.cmds {
		if c.Name == "sfdisk" || c.Name == "wipefs" || c.Name == "cryptsetup" {
			t.Errorf("the disk was touched: %s %v", c.Name, c.Args)
		}
	}
}

func TestEncryptFailureLeavesNoKey(t *testing.T) {
	s := newSetup(t, "01-live-usb-nas", cryptAnswers)
	s.in.TPM = func() bool { return true }
	s.fake.failOn = "systemd-cryptenroll"
	if err := s.in.Run(context.Background()); err == nil {
		t.Fatal("no error")
	}
	if _, err := os.Stat(s.in.keyFile()); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the key file stays: %v", err)
	}
}

func TestTPM2(t *testing.T) {
	root := t.TempDir()
	if TPM2(root) {
		t.Error("a TPM without a file")
	}
	dir := filepath.Join(root, "sys/class/tpm/tpm0")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for v, want := range map[string]bool{"1\n": false, "2\n": true} {
		if err := os.WriteFile(filepath.Join(dir, "tpm_version_major"), []byte(v), 0o644); err != nil {
			t.Fatal(err)
		}
		if TPM2(root) != want {
			t.Errorf("version %q", v)
		}
	}
}
