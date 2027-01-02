// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"encoding/json"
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

// Changing a pool that holds files (DIST-046): disks added, disks taken out,
// another protection. New disks join at once. What takes hours (writing the
// files anew, emptying a disk) is a job in a unit of its own; what it has to
// reach is noted on the disk of the system, and the job begins again after a
// restart: every step looks first at what is done already.

// Why a change is not possible; the pages have words for each.
const (
	RefuseBusy       = "busy"           // the pool is being repaired, checked or changed
	RefuseDegraded   = "degraded"       // a disk is missing or fails: replace it first
	RefuseAway       = "away"           // not mounted, or open for reading only
	RefuseTooFew     = "too_few"        // the protection needs more disks
	RefuseNoRoom     = "no_room"        // the files would not fit
	RefuseNothing    = "nothing"        // it is so already
	RefuseParityOut  = "parity_remove"  // RAID 5 and 6 cannot give a disk back
	RefuseParityGoal = "parity_goal"    // RAID 5 and 6 cannot change the protection
	RefuseParityDisk = "parity_disk"    // smaller than the disks of the array
	RefuseNewPool    = "needs_new_pool" // a pool of whole disks cannot become RAID 5
	RefuseTooLate    = "too_late"       // the change can only be finished
)

// RefusedError is a change that is not possible now.
type RefusedError struct{ Code string }

func (e *RefusedError) Error() string { return "the pool cannot be changed: " + e.Code }

// HealthChanging: whole, and its disks or its protection are being changed.
const HealthChanging = "changing"

// Phases of a change.
const (
	PhaseConvert = "convert" // the files are written with the new protection
	PhaseSpread  = "spread"  // files move to a new disk, or its space is of no use
	PhaseRemove  = "remove"  // a disk is emptied
	PhaseGrow    = "grow"    // the array takes the new disk in
)

// Change is a running change of a pool, as noted in <Checks>/<uuid>.change.
type Change struct {
	Goal string `json:"goal"`
	From string `json:"from"` // layouts, as Layout.Describe says them
	To   string `json:"to"`
	// Added and Remove: btrfs' numbers of the disks.
	Added  []int `json:"added,omitempty"`
	Remove []int `json:"remove,omitempty"`
	// Array: how many disks the md array gets.
	Array   int       `json:"array,omitempty"`
	Started time.Time `json:"started"`
	Phase   string    `json:"phase"`
	// Moving: bytes on the disks to remove when their turn came.
	Moving uint64 `json:"moving,omitempty"`
	// Back: this change takes an earlier one back.
	Back bool `json:"back,omitempty"`
	// Error: why it stopped (no_room, failed); it waits for a person then.
	Error string `json:"error,omitempty"`
}

// Changing is a change for the pages.
type Changing struct {
	Change
	// Progress of the phase, 0–1; -1: not known.
	Progress  float64 `json:"progress"`
	CanCancel bool    `json:"can_cancel"`
}

func (p Paths) changeFile(uuid string) string { return filepath.Join(p.Checks, uuid+".change") }

// LoadChange of the pool x; nil: none.
func LoadChange(p Paths, x Pool) *Change {
	if x.UUID == "" {
		return nil
	}
	data, err := os.ReadFile(p.changeFile(x.UUID))
	if err != nil {
		return nil
	}
	var ch Change
	if json.Unmarshal(data, &ch) != nil {
		return nil
	}
	return &ch
}

func saveChange(p Paths, x Pool, ch *Change) error {
	data, err := json.Marshal(ch)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(p.Checks, 0o755); err != nil {
		return err
	}
	return writeSynced(p.changeFile(x.UUID), data)
}

// writeSynced outlives a power cut: the pool may be half way when it is read.
func writeSynced(path string, data []byte) error {
	tmp := path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o644)
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if err = errors.Join(err, f.Sync(), f.Close()); err != nil {
		return err
	}
	return renameSynced(tmp, path)
}

// --- what a change would give ---------------------------------------------------------

// Shape is a pool before or after a change.
type Shape struct {
	Goal      string `json:"goal"`
	Layout    string `json:"layout"`
	Capacity  uint64 `json:"capacity"`
	Tolerates int    `json:"tolerates"`
	Disks     int    `json:"disks"`
	Unused    uint64 `json:"unused"`
}

// ChangePlan is what a person sees before saying yes.
type ChangePlan struct {
	Now  Shape `json:"now"`
	Then Shape `json:"then"`
	// Used: bytes of the files, versions included.
	Used uint64 `json:"used"`
	// Need: how much Then.Capacity has to be at least.
	Need uint64 `json:"need"`
	// Seconds: a rough guess of how long it takes.
	Seconds uint64 `json:"seconds"`
	// Refuse: why it is not possible, or "".
	Refuse string `json:"refuse,omitempty"`
}

// Wish is the change a person asks for.
type Wish struct {
	Goal   string // "": as it is
	Add    []Disk
	Remove []int // devids
}

// poolDisk is a disk of a mounted btrfs pool.
type poolDisk struct {
	Devid int
	Dev   string
	Size  uint64 // the whole disk
	Limit uint64 // what btrfs uses of it (without the room of BUG-420)
	Alloc uint64 // given to files already
}

var (
	rawDevRE = regexp.MustCompile(`(?m)^\s*devid\s+(\d+)\s+size\s+(\d+)\s+used\s+(\d+)\s+path\s+(/dev/\S+)`)
	rawDfRE  = regexp.MustCompile(`(?m)^(Data|System|Metadata), (\w+): total=(\d+), used=(\d+)`)
)

func poolDisks(ctx context.Context, run Runner, mnt string) ([]poolDisk, error) {
	out, err := run.Run(ctx, "", "btrfs", "filesystem", "show", "--raw", mnt)
	if err != nil {
		return nil, fmt.Errorf("btrfs filesystem show: %w", err)
	}
	var ds []poolDisk
	for _, m := range rawDevRE.FindAllStringSubmatch(out, -1) {
		d := poolDisk{Dev: m[4]}
		d.Devid, _ = strconv.Atoi(m[1])
		d.Limit, _ = strconv.ParseUint(m[2], 10, 64)
		d.Alloc, _ = strconv.ParseUint(m[3], 10, 64)
		size, err := run.Run(ctx, "", "blockdev", "--getsize64", d.Dev)
		if err != nil {
			return nil, fmt.Errorf("size of %s: %w", d.Dev, err)
		}
		if d.Size, err = strconv.ParseUint(strings.TrimSpace(size), 10, 64); err != nil {
			return nil, fmt.Errorf("size of %s: %w", d.Dev, err)
		}
		ds = append(ds, d)
	}
	if len(ds) == 0 {
		return nil, errors.New("btrfs names no disks of the pool")
	}
	return ds, nil
}

// filled: bytes of the files and of btrfs' own records, each counted once.
func filled(ctx context.Context, run Runner, mnt string) (data, meta uint64, err error) {
	out, err := run.Run(ctx, "", "btrfs", "filesystem", "df", "--raw", mnt)
	if err != nil {
		return 0, 0, fmt.Errorf("btrfs filesystem df: %w", err)
	}
	for _, m := range rawDfRE.FindAllStringSubmatch(out, -1) {
		n, _ := strconv.ParseUint(m[4], 10, 64)
		if m[1] == "Data" {
			data += n
		} else {
			meta += n
		}
	}
	return data, meta, nil
}

var mdLayoutRE = regexp.MustCompile(`^mdadm (raid[56]),`)

// GoalOf is the goal that has this layout ("btrfs raid1/raid1").
func GoalOf(layout string) string {
	if m := mdLayoutRE.FindStringSubmatch(layout); m != nil {
		return map[string]string{"raid5": GoalBalanced, "raid6": GoalSafe}[m[1]]
	}
	if m := layoutRE.FindStringSubmatch(layout); m != nil {
		return map[string]string{"single": GoalMaxSpace, "raid1": GoalMirror, "raid1c3": GoalSafe}[m[1]]
	}
	return ""
}

// computeWhole plans goal on whole disks under btrfs, without an md array: a
// pool that has files cannot get one put under it.
func computeWhole(goal string, sizes []uint64) (Shape, string) {
	if goal == GoalBalanced {
		return Shape{}, RefuseNewPool
	}
	if goal == GoalSafe && len(sizes) > 3 {
		p := btrfsCopies(sizes, 3)
		var total uint64
		for _, x := range sizes {
			total += x
		}
		return Shape{Goal: goal, Layout: Layout{Data: "raid1c3", Metadata: "raid1c3"}.Describe(), Capacity: p, Tolerates: 2, Disks: len(sizes), Unused: total - 3*p}, ""
	}
	p, err := Compute(goal, sizes)
	if err != nil {
		return Shape{}, RefuseTooFew
	}
	return Shape{Goal: goal, Layout: p.Layout.Describe(), Capacity: p.Capacity, Tolerates: p.Tolerates, Disks: len(sizes), Unused: p.Unused}, ""
}

// spare is what must stay free after a change: btrfs needs room to work in,
// and a mirror keeps 2 GiB of every disk for a replacement (BUG-420).
func spare(capacity uint64) uint64 {
	return min(max(capacity/20, 1<<30), 64<<30) + 2<<30
}

const (
	rateHDD = 80 << 20 // bytes a second that a disk that works for others, too, gets done
	rateSSD = 300 << 20
)

// rotates: one of the disks has platters.
func rotates(devs []string) bool {
	for _, d := range devs {
		at, _ := filepath.EvalSymlinks(filepath.Join("/sys/class/block", filepath.Base(Backing(d))))
		b, err := os.ReadFile(filepath.Join(at, "queue/rotational"))
		if err != nil { // a partition: the disk is the folder above
			b, err = os.ReadFile(filepath.Join(filepath.Dir(at), "queue/rotational"))
		}
		if err != nil || strings.TrimSpace(string(b)) != "0" {
			return true
		}
	}
	return false
}

// PlanChange tells what a wish gives, or why it is not possible. Nothing is
// changed. An error means that the pool could not be read.
func (c *Creator) PlanChange(ctx context.Context, pool string, w Wish) (ChangePlan, error) {
	x := info(c.Paths, pool)
	if x.Name == "" {
		return ChangePlan{}, fmt.Errorf("no pool %q", pool)
	}
	mnt := filepath.Join(c.Paths.Pools, pool)
	h := Status(ctx, c.Run, c.Paths, pool, c.Exists)
	refuse := ""
	if x.Crypt != "" {
		w.Add = slices.Clone(w.Add)
		for i := range w.Add {
			w.Add[i].Size -= min(w.Add[i].Size, luksHeader)
		}
	}
	switch {
	case !x.Mounted || h.ReadOnly:
		return ChangePlan{Refuse: RefuseAway}, nil
	case x.System && x.Encrypted && len(w.Add) > 0:
		refuse = RefuseSystemOpen
	case h.Change != nil, h.State == HealthRebuilding, h.State == HealthChecking:
		refuse = RefuseBusy
	case h.State != HealthOK:
		refuse = RefuseDegraded
	}
	var plan ChangePlan
	var err error
	if mdLayoutRE.MatchString(x.Layout) {
		plan, err = c.planArray(ctx, x, mnt, w)
	} else {
		plan, err = c.planWhole(ctx, x, mnt, w)
	}
	if refuse != "" {
		plan.Refuse = refuse // stands before what the wish itself lacks
	}
	return plan, err
}

func (c *Creator) planWhole(ctx context.Context, x Pool, mnt string, w Wish) (ChangePlan, error) {
	var plan ChangePlan
	have, err := poolDisks(ctx, c.Run, mnt)
	if err != nil {
		return plan, err
	}
	data, meta, err := filled(ctx, c.Run, mnt)
	if err != nil {
		return plan, err
	}
	plan.Used = data + meta
	now := GoalOf(x.Layout)
	if w.Goal == "" {
		w.Goal = now
	}
	var before, after []uint64
	var devs []string
	var out, alloc, total uint64 // on the disks that leave; on all; their size
	for _, d := range have {
		before = append(before, d.Size)
		devs = append(devs, d.Dev)
		alloc += d.Alloc
		total += d.Size
		if slices.Contains(w.Remove, d.Devid) {
			out += d.Alloc
		} else {
			after = append(after, d.Size)
		}
	}
	if len(before)-len(after) != len(w.Remove) {
		return plan, errors.New("the pool has no such disk")
	}
	var joined uint64
	for _, d := range w.Add {
		after = append(after, d.Size)
		devs = append(devs, d.Path)
		joined += d.Size
	}
	plan.Now, _ = computeWhole(now, before)
	plan.Now.Layout = x.Layout
	if len(after) == 0 {
		plan.Refuse = RefuseTooFew
		return plan, nil
	}
	if plan.Then, plan.Refuse = computeWhole(w.Goal, after); plan.Refuse != "" {
		return plan, nil
	}
	plan.Need = plan.Used + spare(plan.Then.Capacity)
	if plan.Then.Goal == GoalMaxSpace {
		plan.Need += meta // btrfs keeps its own records twice there
	}
	smaller := len(w.Remove) > 0 || plan.Then.Capacity < plan.Now.Capacity
	switch {
	case w.Goal == now && len(w.Add) == 0 && len(w.Remove) == 0:
		plan.Refuse = RefuseNothing
	case smaller && plan.Then.Capacity < plan.Need:
		plan.Refuse = RefuseNoRoom
	}
	// What has to be written: everything for another protection, what lies on
	// the disks that leave, and the share that moves to the new disks.
	write := out
	if w.Goal != now {
		write += data * uint64(plan.Then.Tolerates+1)
	} else if plan.Then.Tolerates > 0 && joined > 0 {
		write += uint64(float64(alloc) * float64(joined) / float64(total+joined))
	}
	rate := uint64(rateSSD)
	if rotates(devs) {
		rate = rateHDD
	}
	plan.Seconds = write/rate + 10
	return plan, nil
}

func (c *Creator) planArray(ctx context.Context, x Pool, mnt string, w Wish) (ChangePlan, error) {
	var plan ChangePlan
	md := mdName(x.Name)
	read := func(name string) uint64 {
		b, _ := os.ReadFile(filepath.Join("/sys/block", md, "md", name))
		n, _, _ := strings.Cut(strings.TrimSpace(string(b)), " ") // "4 (3)" while it grows
		v, _ := strconv.ParseUint(n, 10, 64)
		return v
	}
	n, component := int(read("raid_disks")), read("component_size")<<10
	if md == "" || n == 0 || component == 0 {
		return plan, errors.New("the array of the pool cannot be read")
	}
	data, meta, err := filled(ctx, c.Run, mnt)
	if err != nil {
		return plan, err
	}
	goal, parity := GoalOf(x.Layout), 1
	if goal == GoalSafe {
		parity = 2
	}
	shape := func(n int) Shape {
		return Shape{Goal: goal, Layout: x.Layout, Capacity: uint64(n-parity) * component, Tolerates: parity, Disks: n}
	}
	plan.Now, plan.Then, plan.Used = shape(n), shape(n+len(w.Add)), data+meta
	plan.Need = plan.Used
	for _, d := range w.Add {
		// The array begins a little behind the start of each disk.
		if d.Size < component+arrayOffset {
			plan.Refuse = RefuseParityDisk
		} else {
			plan.Then.Unused += d.Size - component
		}
	}
	switch {
	case len(w.Remove) > 0:
		plan.Refuse, plan.Then = RefuseParityOut, plan.Now
	case w.Goal != "" && w.Goal != goal:
		plan.Refuse, plan.Then = RefuseParityGoal, plan.Now
	case len(w.Add) == 0:
		plan.Refuse = RefuseNothing
	}
	plan.Seconds = component / (rateHDD / 2) // it reads and writes the same disks
	return plan, nil
}

// arrayOffset: mdadm keeps up to 128 MiB before the data; a disk "of the same
// size" of another maker may be some megabytes smaller.
const arrayOffset = 1 << 20

// --- the change itself ----------------------------------------------------------------

// joinScript takes one new disk into the pool and says its number.
const joinScript = poolGuard + `new=$devid
wipefs -a "$new" >&2 || exit 1
btrfs device add -f -K --enqueue "$new" . >&2 || exit 1
btrfs filesystem show . | sed -n "s|.*devid *\([0-9]*\) .* path $new\$|\1|p"`

// StartChange checks a wish once more, takes the new disks into the pool and
// starts the job for the rest.
func (c *Creator) StartChange(ctx context.Context, pool string, w Wish) (_ ChangePlan, err error) {
	plan, err := c.PlanChange(ctx, pool, w)
	if err != nil {
		return plan, err
	}
	if plan.Refuse != "" {
		return plan, &RefusedError{plan.Refuse}
	}
	x := info(c.Paths, pool)
	mnt := filepath.Join(c.Paths.Pools, pool)
	if x.Crypt != "" && len(w.Add) > 0 {
		if w.Add, err = c.encrypt(ctx, x.Name, x.Crypt, w.Add); err != nil {
			return plan, err
		}
		defer func() {
			if err != nil && LoadChange(c.Paths, x) == nil { // they have not joined
				c.forgetVolumes(context.WithoutCancel(ctx), x.Crypt, w.Add)
			}
		}()
	}
	ch := &Change{Goal: plan.Then.Goal, From: x.Layout, To: plan.Then.Layout, Remove: w.Remove, Started: time.Now().UTC().Truncate(time.Second), Phase: PhaseConvert}
	if mdLayoutRE.MatchString(x.Layout) {
		ch.Phase, ch.Array = PhaseGrow, plan.Then.Disks
		md := "/dev/md/" + pool
		for _, d := range w.Add {
			if out, err := c.Run.Run(ctx, "", "wipefs", "-a", d.Path); err != nil {
				return plan, fmt.Errorf("wipefs %s: %w: %s", d.Path, err, strings.TrimSpace(out))
			}
			// As a spare: the job makes it a full member.
			if out, err := c.Run.Run(ctx, "", "mdadm", md, "--add", d.Path); err != nil {
				return plan, fmt.Errorf("mdadm --add %s: %w: %s", d.Path, err, strings.TrimSpace(out))
			}
		}
	}
	for _, d := range w.Add {
		if ch.Array > 0 {
			break
		}
		out, err := c.Run.Run(ctx, "", "sh", "-c", joinScript, "kinolune-pool", mnt, x.UUID, "", "", d.Path)
		id, e := strconv.Atoi(lastLine(out))
		if err != nil || e != nil {
			// The disks before it are empty: out with them again.
			for _, id := range ch.Added {
				_, _ = c.Run.Run(context.WithoutCancel(ctx), "", "sh", "-c", removeScript, "kinolune-pool", mnt, x.UUID, "", "", strconv.Itoa(id))
			}
			return plan, fmt.Errorf("%s was not added: %s", d.Path, strings.TrimSpace(out))
		}
		ch.Added = append(ch.Added, id)
	}
	if err := saveChange(c.Paths, x, ch); err != nil {
		return plan, err
	}
	// From now on a repair, too, brings the files into the new layout.
	if err := c.setLayout(ctx, x, ch.To); err != nil {
		return plan, err
	}
	return plan, ResumeChange(ctx, c.Run, c.Paths, x)
}

func lastLine(s string) string {
	ls := strings.Split(strings.TrimSpace(s), "\n")
	return strings.TrimSpace(ls[len(ls)-1])
}

// setLayout writes what the pool is meant to be into its mount unit.
func (c *Creator) setLayout(ctx context.Context, x Pool, layout string) error {
	if x.Layout == layout {
		return nil
	}
	return c.editUnit(ctx, x, func(text string) string {
		return descriptionRE.ReplaceAllLiteralString(text, fmt.Sprintf("Description=Kinolune pool %s (%s)", x.Name, layout))
	})
}

var descriptionRE = regexp.MustCompile(`(?m)^Description=.*$`)

// editUnit changes the text of the mount unit of a pool; the mount stays.
func (c *Creator) editUnit(ctx context.Context, x Pool, edit func(string) string) error {
	path := c.unitPath(filepath.Join(c.Paths.Pools, x.Name))
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if err := writeSynced(path, []byte(edit(string(data)))); err != nil {
		return err
	}
	if out, err := c.Run.Run(ctx, "", "systemctl", "daemon-reload"); err != nil {
		return fmt.Errorf("systemctl daemon-reload: %w: %s", err, strings.TrimSpace(out))
	}
	return nil
}

func changeUnit(pool string) string { return "kinolune-change-" + pool + ".service" }

// ResumeChange starts the job of a noted change, unless it runs or waits for a
// person. The timer of the pools calls it: after a restart the job goes on.
func ResumeChange(ctx context.Context, run Runner, p Paths, x Pool) error {
	ch := LoadChange(p, x)
	if ch == nil || ch.Error != "" {
		return nil
	}
	unit := changeUnit(x.Name)
	if _, err := run.Run(ctx, "", "systemctl", "is-active", "--quiet", unit); err == nil {
		return nil
	}
	_, _ = run.Run(ctx, "", "systemctl", "reset-failed", unit)
	if out, err := run.Run(ctx, "", "systemd-run", "--unit="+unit, "--collect", "--service-type=exec",
		"--property=Nice=10", "--property=IOSchedulingClass=best-effort", "--property=IOSchedulingPriority=7",
		"--description=Kinolune OS: the pool "+x.Name+" is being changed",
		"/usr/libexec/alpha/alpha-admin-priv", "change-pool", x.Name); err != nil {
		return fmt.Errorf("the change of pool %s was not started: %w: %s", x.Name, err, strings.TrimSpace(out))
	}
	return nil
}

// RetryChange goes on with a change that stopped with an error.
func (c *Creator) RetryChange(ctx context.Context, pool string) error {
	x := info(c.Paths, pool)
	ch := LoadChange(c.Paths, x)
	if ch == nil {
		return &RefusedError{RefuseNothing}
	}
	ch.Error = ""
	if err := saveChange(c.Paths, x, ch); err != nil {
		return err
	}
	return ResumeChange(ctx, c.Run, c.Paths, x)
}

// canCancel: the disks that are still there can carry what the pool was.
func canCancel(ch *Change, disks int) bool {
	if ch.Array > 0 || ch.Back {
		return false
	}
	need := map[string]int{GoalMaxSpace: 1, GoalMirror: 2, GoalSafe: 3}[GoalOf(ch.From)]
	return need > 0 && disks-len(ch.Added) >= need
}

// CancelChange stops a change and brings the pool back to what it was. Disks
// that were taken out already stay out; the ones that were added leave again.
func (c *Creator) CancelChange(ctx context.Context, pool string) error {
	x := info(c.Paths, pool)
	ch := LoadChange(c.Paths, x)
	if ch == nil {
		return &RefusedError{RefuseNothing}
	}
	mnt := filepath.Join(c.Paths.Pools, pool)
	have, err := poolDisks(ctx, c.Run, mnt)
	if err != nil {
		return err
	}
	if !canCancel(ch, len(have)) {
		return &RefusedError{RefuseTooLate}
	}
	c.stopChange(ctx, pool)
	back := &Change{Goal: GoalOf(ch.From), From: ch.To, To: ch.From, Remove: ch.Added, Back: true, Phase: PhaseConvert, Started: time.Now().UTC().Truncate(time.Second)}
	if err := saveChange(c.Paths, x, back); err != nil {
		return err
	}
	if err := c.setLayout(ctx, x, back.To); err != nil {
		return err
	}
	return ResumeChange(ctx, c.Run, c.Paths, x)
}

// stopChange ends the job; the note stays.
func (c *Creator) stopChange(ctx context.Context, pool string) {
	mnt := filepath.Join(c.Paths.Pools, pool)
	// The kernel ends its work at the next step and only then does the job end.
	_, _ = c.Run.Run(ctx, "", "systemctl", "kill", "--kill-whom=main", changeUnit(pool))
	_, _ = c.Run.Run(ctx, "", "btrfs", "balance", "cancel", mnt)
	_, _ = c.Run.Run(ctx, "", "btrfs", "device", "remove", "cancel", mnt)
	_, _ = c.Run.Run(ctx, "", "systemctl", "stop", changeUnit(pool))
}

// Every script below runs behind poolGuard. waitBalance waits for work that
// btrfs took up again by itself when the pool was mounted.
const waitBalance = `while btrfs balance status . | grep -q 'is running'; do sleep 2; done
case $(btrfs balance status . 2>/dev/null) in *"is paused"*) btrfs balance cancel . ;; esac
`

const convertScript = poolGuard + waitBalance + `release
try=1
until said=$(LC_ALL=C btrfs balance start --force "-dconvert=$data,soft" "-mconvert=$meta,soft" "-sconvert=$meta,soft" . 2>&1); do
  echo "$said" >&2
  case $said in *"No space left on device"*) ;; *) exit 1 ;; esac
  [ "$try" -lt 3 ] || exit 28
  try=$((try + 1))
  # Reserved and quite empty: given back, then it is asked again (BUG-420).
  btrfs balance start -dusage=0 -musage=0 . >/dev/null 2>&1 || true
  btrfs filesystem sync . || true
done`

const removeScript = poolGuard + waitBalance + `release
devices | grep -q "^$devid " || exit 0
said=$(LC_ALL=C btrfs device remove --enqueue "$devid" . 2>&1) && exit 0
echo "$said" >&2
case $said in *"No space left on device"*) exit 28 ;; esac
exit 1`

const spreadScript = poolGuard + `release
btrfs balance status . | grep -q 'is running' && exit 0
exec btrfs balance start --full-balance -d .`

const settleScript = poolGuard + `keep now || true
[ ! -x /usr/libexec/alpha/alpha-notify ] || /usr/libexec/alpha/alpha-notify mounts || true
btrfs filesystem show . | sed -n 's|.* path \(/dev/[^ ]*\)$|\1|p' | xargs -r timeout 30 udevadm trigger --settle --action=change || true`

var stopGrace = 2 * time.Second

var errNoRoom = errors.New("btrfs has no room left")

// RunChange is the job: it brings the pool to what its note says.
func (c *Creator) RunChange(ctx context.Context, pool string) error {
	x := info(c.Paths, pool)
	ch := LoadChange(c.Paths, x)
	if ch == nil || ch.Error != "" {
		return nil
	}
	// The power went between the note and the unit: with the old layout there a
	// repair would later undo this change.
	if err := c.setLayout(ctx, x, ch.To); err != nil {
		return err
	}
	x.Layout = ch.To
	if !c.whole(ctx, x) {
		return errors.New("the pool is not whole now, the change waits")
	}
	var err error
	if ch.Array > 0 {
		err = c.growArray(ctx, x, ch)
	} else {
		err = c.changeWhole(ctx, x, ch)
	}
	if err != nil {
		// systemd stops btrfs and this job together; who is first is chance.
		select {
		case <-ctx.Done():
		case <-time.After(stopGrace):
		}
	}
	if ctx.Err() != nil {
		return ctx.Err() // the machine goes down, or somebody cancelled
	}
	if err == nil {
		return os.Remove(c.Paths.changeFile(x.UUID))
	}
	if !c.whole(ctx, x) {
		return fmt.Errorf("a disk is gone, the change waits for its replacement: %w", err)
	}
	ch.Error = "failed"
	if errors.Is(err, errNoRoom) {
		ch.Error = RefuseNoRoom
		_, _ = c.guarded(ctx, x, settleScript, layoutData(x.Layout), "")
	}
	return errors.Join(err, saveChange(c.Paths, x, ch))
}

// whole: mounted for writing with all its disks.
func (c *Creator) whole(ctx context.Context, x Pool) bool {
	mnt := filepath.Join(c.Paths.Pools, x.Name)
	if _, _, mounted := Usage(mnt); !mounted {
		return false
	}
	h := Status(ctx, c.Run, c.Paths, x.Name, c.Exists)
	return h.State == HealthChanging || h.State == HealthOK
}

func layoutData(layout string) string {
	if m := layoutRE.FindStringSubmatch(layout); m != nil {
		return m[1]
	}
	return ""
}

// guarded runs a script behind poolGuard.
func (c *Creator) guarded(ctx context.Context, x Pool, script, data, meta string, more ...string) (string, error) {
	mnt := filepath.Join(c.Paths.Pools, x.Name)
	out, err := c.Run.Run(ctx, "", "sh", append([]string{"-c", script, "kinolune-pool", mnt, x.UUID, data, meta}, more...)...)
	if err == nil {
		return out, nil
	}
	if strings.Contains(out, "No space left on device") {
		return out, errNoRoom
	}
	return out, fmt.Errorf("a step of the change failed: %s", strings.TrimSpace(out)) // err repeats the whole script
}

func (c *Creator) changeWhole(ctx context.Context, x Pool, ch *Change) error {
	m := layoutRE.FindStringSubmatch(ch.To)
	if m == nil {
		return fmt.Errorf("unknown layout %q", ch.To)
	}
	data, meta := m[1], m[2]
	mnt := filepath.Join(c.Paths.Pools, x.Name)
	phase := func(name string) error { ch.Phase = name; return saveChange(c.Paths, x, ch) }

	if err := phase(PhaseConvert); err != nil {
		return err
	}
	if _, err := c.guarded(ctx, x, convertScript, data, meta); err != nil {
		return err
	}
	for _, id := range ch.Remove {
		have, err := poolDisks(ctx, c.Run, mnt)
		if err != nil {
			return err
		}
		ch.Moving = 0
		for _, d := range have {
			if slices.Contains(ch.Remove, d.Devid) {
				ch.Moving += d.Alloc
			}
		}
		if err := phase(PhaseRemove); err != nil {
			return err
		}
		if _, err := c.guarded(ctx, x, removeScript, data, meta, strconv.Itoa(id)); err != nil {
			return err
		}
	}
	if copies := copiesOf(data); copies > 1 {
		if err := phase(PhaseSpread); err != nil {
			return err
		}
		if err := c.spread(ctx, x, data, copies); err != nil {
			return err
		}
	}
	_, err := c.guarded(ctx, x, settleScript, data, meta)
	return err
}

func copiesOf(profile string) int {
	return map[string]int{"raid1": 2, "raid1c3": 3}[profile]
}

// wasted: how much of the free space lies on one disk alone, where btrfs finds
// no second place for the other copy.
func wasted(ds []poolDisk, copies int) uint64 {
	var most, sum uint64
	for _, d := range ds {
		free := d.Limit - min(d.Alloc, d.Limit)
		most = max(most, free)
		sum += free
	}
	if share := sum / uint64(copies); most > share {
		return most - share
	}
	return 0
}

// enough is how much may stay wasted: 2 GiB, and less on a small pool, where
// 2 GiB is a good part of a disk.
func enough(ds []poolDisk) uint64 {
	var whole uint64
	for _, d := range ds {
		whole += d.Limit
	}
	return min(2<<30, whole/32)
}

var spreadPoll = 5 * time.Second

// spread moves files to a new disk until the space on it can be used: a full
// mirror of two disks stays full with an empty third one (both copies need a
// disk with room). Moving everything would take much longer, so btrfs is
// stopped as soon as it is enough.
func (c *Creator) spread(ctx context.Context, x Pool, data string, copies int) error {
	mnt := filepath.Join(c.Paths.Pools, x.Name)
	spreadOut := func() (bool, error) {
		ds, err := poolDisks(ctx, c.Run, mnt)
		return wasted(ds, copies) <= enough(ds), err
	}
	if ok, err := spreadOut(); err != nil || ok {
		return err
	}
	done := make(chan error, 1)
	go func() { _, err := c.guarded(ctx, x, spreadScript, data, data); done <- err }()
	stopped := false
	for {
		select {
		case err := <-done:
			if stopped || ctx.Err() != nil {
				return ctx.Err()
			}
			return err
		case <-time.After(spreadPoll):
			if ok, err := spreadOut(); err == nil && ok && !stopped {
				stopped = true
				_, _ = c.Run.Run(ctx, "", "btrfs", "balance", "cancel", mnt)
			}
		}
	}
}

// growArray waits for the array to take the new disk in, then gives its space
// to the files. md goes on by itself after a power cut.
func (c *Creator) growArray(ctx context.Context, x Pool, ch *Change) error {
	name := mdName(x.Name)
	if name == "" {
		return errors.New("the array of the pool is not there")
	}
	read := func(f string) string {
		b, _ := os.ReadFile(filepath.Join("/sys/block", name, "md", f))
		return strings.TrimSpace(string(b))
	}
	n, _, _ := strings.Cut(read("raid_disks"), " ")
	if have, _ := strconv.Atoi(n); have < ch.Array {
		if out, err := c.Run.Run(ctx, "", "mdadm", "--grow", "/dev/md/"+x.Name, "--raid-devices="+strconv.Itoa(ch.Array)); err != nil {
			return fmt.Errorf("mdadm --grow: %w: %s", err, strings.TrimSpace(out))
		}
	}
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(spreadPoll):
		}
		if a := read("sync_action"); a == "idle" && read("reshape_position") == "none" {
			break
		} else if a == "frozen" || a == "idle" {
			// Cut off, and mdadm has not taken it up again.
			_, _ = c.Run.Run(ctx, "", "mdadm", "--grow", "--continue", "/dev/md/"+x.Name)
		}
	}
	_, err := c.guarded(ctx, x, poolGuard+"exec btrfs filesystem resize max .", "", "")
	return err
}

// ChangeProgress of the change that runs in pool, 0–1; -1: not known.
func ChangeProgress(ctx context.Context, run Runner, p Paths, pool string) float64 {
	x := info(p, pool)
	ch := LoadChange(p, x)
	if ch == nil {
		return -1
	}
	return changing(ctx, run, p, x, ch).Progress
}

// changing fills in how far the noted change of a pool is.
func changing(ctx context.Context, run Runner, p Paths, x Pool, ch *Change) *Changing {
	out := &Changing{Change: *ch, Progress: -1}
	mnt := filepath.Join(p.Pools, x.Name)
	if ch.Array > 0 {
		b, _ := os.ReadFile(filepath.Join("/sys/block", mdName(x.Name), "md", "sync_completed"))
		if done, total, ok := fraction(strings.TrimSpace(string(b))); ok {
			out.Progress = float64(done) / float64(total)
		}
		return out
	}
	have, err := poolDisks(ctx, run, mnt)
	if err != nil {
		return out
	}
	out.CanCancel = canCancel(ch, len(have))
	switch ch.Phase {
	case PhaseConvert:
		balance, _ := run.Run(ctx, "", "btrfs", "balance", "status", mnt)
		if m := leftRE.FindStringSubmatch(balance); m != nil {
			left, _ := strconv.Atoi(m[1])
			out.Progress = 1 - float64(left)/100
		}
	case PhaseRemove:
		var left uint64
		for _, d := range have {
			if slices.Contains(ch.Remove, d.Devid) {
				left += d.Alloc
			}
		}
		if ch.Moving > 0 {
			out.Progress = 1 - min(float64(left)/float64(ch.Moving), 1)
		}
	}
	return out
}
