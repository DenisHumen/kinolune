// SPDX-License-Identifier: MPL-2.0

package disks

import (
	"context"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

const piece = 4 << 20

// aligned memory, as O_DIRECT wants it.
func aligned(n int) ([]byte, func(), error) {
	b, err := syscall.Mmap(-1, 0, n, syscall.PROT_READ|syscall.PROT_WRITE, syscall.MAP_ANON|syscall.MAP_PRIVATE)
	if err != nil {
		return nil, nil, err
	}
	return b, func() { _ = syscall.Munmap(b) }, nil
}

// open past the memory of the system, where it can be.
func open(path string, flags int) (*os.File, error) {
	f, err := os.OpenFile(path, flags|syscall.O_DIRECT, 0)
	if errors.Is(err, syscall.EINVAL) {
		f, err = os.OpenFile(path, flags, 0)
	}
	return f, err
}

// Zero writes zeros over the whole disk. O_EXCL: the kernel refuses a disk
// that somebody uses, however it came to that after the check.
func Zero(ctx context.Context, device string, progress func(float64)) error {
	f, err := open(device, os.O_WRONLY|syscall.O_EXCL)
	if err != nil {
		return err
	}
	defer f.Close()
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil || size == 0 {
		return errors.Join(fmt.Errorf("the size of %s is not known", device), err)
	}
	b, free, err := aligned(piece)
	if err != nil {
		return err
	}
	defer free()
	for at := int64(0); at < size; {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		n, err := f.WriteAt(b[:min(int64(len(b)), size-at)], at)
		if err != nil {
			return err
		}
		at += int64(n)
		progress(float64(at) / float64(size))
	}
	return f.Sync()
}

// BlinkFor is how long a lamp blinks.
const BlinkFor = time.Minute

// Locate is the switch of the lamp beside the bay, "" without one. Servers
// with a backplane have it; sys is /sys.
func Locate(sys, device string) string {
	all, _ := filepath.Glob(filepath.Join(sys, "class/enclosure/*/*/device/block", filepath.Base(device)))
	for _, at := range all {
		sw := filepath.Join(at, "../../../locate")
		if _, err := os.Stat(sw); err == nil {
			return sw
		}
	}
	return ""
}

// Blink the lamp of the disk until ctx ends. Without a lamp of its own the
// disk reads in bursts, and the lamp of its work blinks evenly.
func Blink(ctx context.Context, sys, device string) error {
	if sw := Locate(sys, device); sw != "" {
		if err := os.WriteFile(sw, []byte("1"), 0); err == nil {
			<-ctx.Done()
			return os.WriteFile(sw, []byte("0"), 0)
		}
	}
	f, err := open(device, os.O_RDONLY)
	if err != nil {
		return err
	}
	defer f.Close()
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		return err
	}
	b, free, err := aligned(1 << 20)
	if err != nil {
		return err
	}
	defer free()
	pieces := max(size/int64(len(b)), 1)
	for ctx.Err() == nil {
		for end := time.Now().Add(500 * time.Millisecond); time.Now().Before(end) && ctx.Err() == nil; {
			if _, err := f.ReadAt(b, rand.Int64N(pieces)*int64(len(b))); err != nil && !errors.Is(err, io.EOF) && !errors.Is(err, syscall.EIO) {
				return err
			}
		}
		select {
		case <-ctx.Done():
		case <-time.After(500 * time.Millisecond):
		}
	}
	return nil
}
