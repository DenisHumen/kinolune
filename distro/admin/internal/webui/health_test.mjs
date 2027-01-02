// SPDX-License-Identifier: MPL-2.0
// Tests of static/js/health.js; TestPages of webui_test.go runs them with node.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

const code = readFileSync(new URL('./static/js/health.js', import.meta.url), 'utf8');
const { examine, levels, tight, worst } = await import(`data:text/javascript,${encodeURIComponent(code)}`);

const ok = (data) => ({ status: 'ok', data });
/** A server where all is well, with some sources replaced. */
const server = (more = {}) => ({
  notices: ok({ notices: [] }), services: ok({ services: [{ name: 'smb.service', active_state: 'active' }] }),
  disks: ok({ drives: [disk('A', 'sda'), disk('B', 'sdb')] }), storage: ok({ pools: [pool()], archives: [] }),
  backups: ok({ targets: [] }), apps: ok({ apps: [] }), network: ok({ connectivity: 'full' }), ...more,
});
const disk = (id, dev, status = 'ok') => ({ id, devices: [`/dev/${dev}`], blocks: [], health: { status } });
const pool = (health = {}) => ({ name: 'media', mounted: true, health: { state: 'ok', members: [{ device: 'sda', state: 'ok', errors: 0 }, { device: 'sdb', state: 'ok', errors: 0 }], ...health } });
const brief = (h) => h.troubles.map((x) => `${x.level} ${x.ref} ${x.code}`);

test('a healthy server has no marks', () => {
  const h = examine(server());
  assert.equal(h.level, 'ok');
  assert.deepEqual(h.marks, {});
  assert.deepEqual(h.troubles, []);
});

test('a failed backup is seen, with its notice in the same trouble', () => {
  const h = examine(server({
    backups: ok({ targets: [{ id: 'b1', confirmed: true, enabled: true, status: { error: 'no_space' } }] }),
    notices: ok({ notices: [{ id: 1, code: 'backup_failed', level: 'critical', params: { id: 'b1' } }] }),
  }));
  assert.equal(h.level, 'bad');
  assert.deepEqual(brief(h), ['bad backup/b1 backup_failed']);
  assert.equal(h.troubles[0].notices.length, 1);
  assert.deepEqual(h.marks, { 'backup/b1': 'bad' });
});

test('a notice about a backup that was deleted says nothing', () => {
  const h = examine(server({ notices: ok({ notices: [{ id: 1, code: 'backup_failed', level: 'critical', params: { id: 'gone' } }] }) }));
  assert.equal(h.level, 'ok');
});

test('a copy waiting for its key, a turned off one, a running one', () => {
  const b = (more, status = {}) => ({ id: 'b1', confirmed: true, enabled: true, status, ...more });
  assert.equal(levels.backup(b({ confirmed: false })), 'warn');
  assert.equal(levels.backup(b({ enabled: false })), 'off');
  assert.equal(levels.backup(b({}, { running: true })), 'busy');
  assert.equal(levels.backup(b({}, { success: true })), 'ok');
  assert.equal(levels.backup(b({}, { check_error: 'damaged' })), 'bad');
});

test('a storage that is whole again is not marked by its old notice', () => {
  const lost = ok({ notices: [{ id: 1, code: 'raid_degraded', level: 'critical', params: { array: 'media' } }] });
  assert.deepEqual(examine(server({ notices: lost })).marks, {});
  const sick = examine(server({ notices: lost, storage: ok({ pools: [pool({ state: 'degraded' })], archives: [] }) }));
  assert.deepEqual(sick.marks, { 'pool/media': 'bad' });
  assert.equal(sick.troubles[0].notices.length, 1);
});

test('read errors mark the disk, not its storage', () => {
  const h = examine(server({ storage: ok({ pools: [pool({ members: [{ device: 'sda', state: 'ok', errors: 0 }, { device: '/dev/sdb', state: 'ok', errors: 7 }] })], archives: [] }) }));
  assert.equal(h.level, 'warn');
  assert.deepEqual(brief(h), ['warn disk/B disk_errors']);
  assert.deepEqual(h.marks, { 'disk/B': 'warn' });
});

test('read errors of a disk nobody knows stay on the storage', () => {
  const h = examine(server({ storage: ok({ pools: [pool({ members: [{ device: 'sdz', state: 'ok', errors: 2 }] })], archives: [] }) }));
  assert.deepEqual(h.marks, { 'pool/media': 'warn' });
});

test('one dying disk is one trouble, although three sources tell about it', () => {
  const h = examine(server({
    disks: ok({ drives: [disk('A', 'sda'), disk('B', 'sdb', 'failing')] }),
    storage: ok({ pools: [pool({ state: 'degraded', members: [{ device: 'sda', state: 'ok', errors: 0 }, { device: 'sdb', state: 'failed', errors: 9 }] })], archives: [] }),
    notices: ok({ notices: [{ id: 1, code: 'disk_smart', level: 'critical', params: { disk: '/dev/sdb' } }] }),
  }));
  assert.equal(h.troubles.length, 1);
  assert.deepEqual(h.marks, { 'disk/B': 'bad' });
});

test('a lost disk marks the storage: there is nothing else to mark', () => {
  const h = examine(server({ storage: ok({ pools: [pool({ state: 'degraded', members: [{ device: 'sda', state: 'ok', errors: 0 }, { device: '', state: 'missing', errors: 0 }] })], archives: [] }) }));
  assert.deepEqual(brief(h), ['bad pool/media pool_degraded']);
});

test('a stopped service marks what it serves', () => {
  const h = examine(server({ services: ok({ services: [{ name: 'smb.service', active_state: 'failed' }, { name: 'sshd.service', active_state: 'failed' }] }) }));
  assert.deepEqual(h.marks, { 'group/shares': 'bad', 'service/sshd.service': 'bad' });
});

test('work in progress is a mark but not a trouble', () => {
  const h = examine(server({ storage: ok({ pools: [pool({ state: 'rebuilding' })], archives: [] }) }));
  assert.equal(h.level, 'ok');
  assert.deepEqual(h.marks, { 'pool/media': 'busy' });
});

test('the worst comes first, and among the worst the disks', () => {
  const h = examine(server({
    apps: ok({ apps: [{ id: 'kavita', status: { state: 'restarting' } }] }),
    disks: ok({ drives: [disk('A', 'sda', 'warning'), disk('B', 'sdb', 'failing')] }),
  }));
  assert.deepEqual(brief(h), ['bad disk/B disk_failing', 'bad container/kavita app_start', 'warn disk/A disk_wearing']);
});

test('what could not be read is unknown, never fine', () => {
  const h = examine(server({ storage: { status: 'error', error: { code: 'system' } } }));
  assert.equal(h.level, 'unknown');
  assert.deepEqual(h.marks, { 'group/pools': 'unknown' });
});

test('before the first answers nothing is claimed', () => {
  assert.equal(examine({ notices: { status: 'loading' }, services: { status: 'loading' }, disks: { status: 'loading' } }).level, 'unknown');
  assert.equal(worst('ok', 'busy', 'warn'), 'warn');
});

test('a storage that is nearly full says so, not "all right"', () => {
  const full = (code, params) => examine(server({ notices: ok({ notices: [{ id: 1, code, level: 'critical', params }] }) }));
  assert.equal(tight(full('space_full', { path: '/var/srv/media' }), 'pool/media'), 'bad');
  assert.equal(tight(full('pool_full_of_files', { pool: 'media' }), 'pool/media'), 'bad');
  assert.equal(tight(full('no_reserve', { pool: 'media' }), 'pool/media'), '');
  assert.equal(tight(examine(server()), 'pool/media'), '');
});

test('a message put away does not make room in a storage', () => {
  const x = examine(server({ notices: ok({ notices: [{ id: 1, read: true, code: 'space_full', level: 'critical', params: { path: '/var/srv/pools/media' } }] }) }));
  assert.equal(x.troubles.length, 0);
  assert.equal(tight(x, 'pool/media'), 'bad');
});

test('the full part of the system is not a full storage', () => {
  const x = examine(server({ notices: ok({ notices: [{ id: 1, code: 'space_full', level: 'critical', params: { path: '/var' } }] }) }));
  assert.deepEqual(x.troubles.map((y) => y.ref), ['system/all']);
  assert.equal(tight(x, 'pool/media'), '');
});
