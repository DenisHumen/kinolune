// SPDX-License-Identifier: MPL-2.0
// The node object (DIST-040 spec §4.2, §4.3, §4.5, §4.9): Summary · Updates ·
// Users · Access. The power actions (reboot / shut down) live only in this
// object header. Data comes from the shared store; changes go through api.js
// with a localized task label, then refresh the sources they touched.

import { ApiError, del, post, put, waitForService } from '../api.js';
import { levels, store } from '../store.js';
import {
  alert, button, buildDate, bytes, caption, chart, confirmDialog, copyButton, currentLang, date, dateTime, dialog,
  duration, empty, errText, errorBox, field, formDialog, h, icon, kv, lamp, linkButton, menuButton, meter, num,
  objectHeader, osFullName, osName, osVersion, panel, percent, rate, select, settingRow, skeleton, spinner, status, t, table, tabs, tag,
  tasks, tn, toast, when, driveName, driveWord, has, isPhone, archiveWord, poolWord, updErrText,
} from '../ui.js';

const RELEASES_URL = 'https://github.com/DenisHumen/kinolune/releases';
/** The media library root of Kinolune OS (storage/create.go, samba.MediaDir). */
const MEDIA_ROOT = '/var/srv/media';
const NOTICES_SHOWN = 6;

// --- small helpers ---------------------------------------------------------------------------

const levelText = (lv) => ({
  ok: t('level.ok'), warn: t('level.warn'), bad: t('level.bad'), off: t('level.off'), unknown: t('level.unknown'),
}[lv] || t('level.unknown'));

/** Replaces {name} placeholders of an already translated string with nodes or text. */
function fill(text, vars) {
  return String(text).split(/(\{\w+\})/).filter(Boolean).map((part) => {
    const m = /^\{(\w+)\}$/.exec(part);
    return m && m[1] in vars ? vars[m[1]] : part;
  });
}

/** Text of nodes/strings, e.g. for an aria-label built from a title with a mono part. */
const textOf = (parts) => h('span', parts).textContent;

/**
 * Runs fn (which rebuilds part of `box`) and gives focus back, so polling never
 * steals the keyboard focus: to the element with the same data-testid, else
 * the new H1 (a rebuilt object header), else — when the focused row went away
 * or its control changed (a notice marked as read) — the same place in the
 * list (the next row, or the previous one at the end), else the panel.
 */
function keepFocus(box, fn) {
  const a = document.activeElement;
  const inside = Boolean(a) && a !== document.body && box.contains(a);
  const tid = inside ? a.getAttribute('data-testid') : null;
  const wasH1 = inside && a.matches('h1');
  const row = inside ? a.closest('[data-key]') : null;
  const rowTag = row ? row.tagName.toLowerCase() : '';
  const idx = row ? [...row.parentNode.children].indexOf(row) : -1;
  fn();
  if (!inside || (a.isConnected && document.activeElement === a)) return;
  let n = tid ? box.querySelector(`[data-testid="${CSS.escape(tid)}"]`) : null;
  if (!n && wasH1) n = box.querySelector('h1');
  if (!n && row) {
    const rows = box.querySelectorAll(`${rowTag}[data-key]`);
    const r = rows.length ? rows[Math.min(idx, rows.length - 1)] : null;
    n = r ? (r.querySelector('td.actions button') || [...r.querySelectorAll('button')].pop() || r.querySelector('a[href]')) : null;
    if (!n) n = box.closest('.panel[tabindex]') || (box.matches('.panel[tabindex]') ? box : null) || document.querySelector('#main h1');
  }
  if (n && n !== document.activeElement) n.focus({ preventScroll: true });
}

/** An error slot placed before `anchor` inside `parent` only while there is something to show. */
function slotBefore(parent, anchor) {
  let el = null;
  return (node) => {
    if (!node) { if (el) el.remove(); el = null; return; }
    if (!el) { el = h('div.body'); parent.insertBefore(el, anchor); }
    el.replaceChildren(node);
  };
}

const cockpitUrl = () => `https://${location.hostname}:9090/`;
const stripDev = (x) => String(x || '').replace(/^\/dev\//, '');
const isMediaPath = (path, sys) => Boolean(path) && (path === MEDIA_ROOT || path === (sys && sys.install && sys.install.data_pool_path));

/** The drive of a kernel device name ("/dev/sdb", "sdb1"), from /disks. */
function driveByDevice(disks, dev) {
  const k = stripDev(dev);
  if (!k) return null;
  return ((disks && disks.drives) || []).find((d) => [d.id, ...(d.devices || []), ...(d.blocks || []).map((b) => b.device)]
    .some((x) => x && stripDev(x) === k)) || null;
}

/** "build 18 Dec 2026" from an image version, or ''. */
function buildText(v) {
  const d = buildDate(v);
  return d ? t('node.build_of', { date: date(d) }) : '';
}

const channelWord = (c) => ({ stable: t('upd.channel.stable'), beta: t('upd.channel.beta') }[c] || c || '—');

// --- tabs and the object frame ---------------------------------------------------------------

/** The node's tab list (the Updates tab keeps data-testid "nav-updates" for the e2e). */
export function nodeTabs(ctx) {
  const upd = ctx.store.data('update');
  return [
    { id: 'summary', label: t('tab.summary'), href: '#/node' },
    { id: 'updates', label: t('tab.updates'), href: '#/node/updates', testid: 'nav-updates', dot: upd && upd.available ? 'warn' : null, dotLabel: t('upd.state.available') },
    ctx.features.users ? { id: 'users', label: t('tab.users'), href: '#/node/users' } : null,
    { id: 'access', label: t('tab.access'), href: '#/node/access' },
  ].filter(Boolean);
}

const VIEWS = { summary: summaryTab, updates: updatesTab, users: usersTab, access: accessTab };

export async function view(main, ctx) {
  const tab = ctx.params.tab || 'summary';
  if (!VIEWS[tab] || (tab === 'users' && !ctx.features.users)) {
    location.replace('#/node');
    return;
  }
  const content = nodeFrame(main, ctx, tab);
  await VIEWS[tab](content, ctx, main);
}

/** Fact of the node header: "Kinolune OS 0.1.0 · running for 3 d 4 h". */
function nodeFact(sys) {
  return [
    sys.os_version ? `Kinolune OS ${osName(sys.os_version)}` : null,
    sys.uptime_seconds ? t('node.up_for', { d: duration(sys.uptime_seconds) }) : null,
  ].filter(Boolean).join(' · ');
}

/** Header actions: the only place of Reboot / Shut down, plus Cockpit (enabled when its opening is open). */
function headerActions(ctx, main, cockpit) {
  return [
    { label: t('power.reboot'), icon: 'refresh', testid: 'node-reboot', onClick: () => powerAction(ctx, main, 'reboot') },
    { label: t('power.poweroff'), icon: 'power', kind: 'danger', testid: 'node-poweroff', onClick: () => powerAction(ctx, main, 'poweroff') },
    cockpit === 'open'
      ? { label: t('fw.cockpit'), kind: 'ghost', href: cockpitUrl(), external: true, testid: 'node-cockpit' }
      : { label: t('node.cockpit_enable'), kind: 'ghost', href: '#/node/access', testid: 'node-cockpit' },
  ];
}

/**
 * Builds the object header and the tab strip once; afterwards only the lamp,
 * the fact and the Updates tab dot change in place. The header is rebuilt
 * only when the host name or the Cockpit availability changes.
 */
function nodeFrame(main, ctx, active) {
  let head = null;
  let headKey = '';
  const strip = tabs({ ctx, items: nodeTabs(ctx), active, label: t('node.views') });
  const content = h('div.content');
  const draw = (s) => {
    const sys = s.data('system') || {};
    const fw = s.data('firewall');
    const opening = fw && (fw.openings || []).find((o) => o.name === 'cockpit');
    // Not known yet counts as closed: the header is not rebuilt when the firewall answer comes in.
    const cockpit = opening && opening.open ? 'open' : 'closed';
    const name = ctx.host() || sys.hostname || 'Kinolune OS';
    const level = s.health.level;
    const key = `${name}|${cockpit}`;
    if (key !== headKey) {
      headKey = key;
      const el = objectHeader({
        ctx, level, levelLabel: levelText(level), name, fact: nodeFact(sys) || ' ',
        actions: headerActions(ctx, main, cockpit), testid: 'node-head',
      });
      if (head) keepFocus(main, () => head.replaceWith(el));
      head = el;
    } else {
      const dot = head.querySelector(':scope > .dot');
      if (dot) { dot.className = `dot ${level}`; dot.setAttribute('aria-label', levelText(level)); }
      const fact = head.querySelector(':scope > .fact');
      if (fact) fact.textContent = nodeFact(sys) || ' ';
    }
    const tab = strip && strip.querySelector('[data-tab="updates"]');
    if (tab) {
      const upd = s.data('update');
      const dot = tab.querySelector('.dot');
      if (upd && upd.available && !dot) tab.append(lamp('warn', t('upd.state.available')));
      else if (!(upd && upd.available) && dot) dot.remove();
    }
  };
  draw(ctx.store);
  main.append(...[head, strip, content].filter(Boolean));
  ctx.watch(['system', 'notices', 'services', 'disks', 'storage', 'update', 'firewall'], draw, { now: false });
  return content;
}

// --- power ------------------------------------------------------------------------------------

/** The localized name of an inhibitor's owner (a unit id such as "alpha-media"), else the raw id. */
function inhibitorWho(who) {
  const w = String(who || '');
  for (const k of [`svc.name.${w}`, `svc.name.${w}.service`]) if (has(k)) return t(k);
  return w || '—';
}

/**
 * One inhibitor line: the localized owner, then what it is doing. Our media
 * server's reason is a known case (playback); any other reason is a raw
 * English string from systemd and goes after the name as muted mono text.
 */
function inhibitorLine(i) {
  // A disk of a pool is being filled, or its copies are compared (BUG-397).
  const pool = i.who === 'kinolune-storage' && /^(.+): (rebuilding|checking|changing)$/.exec(String(i.why || ''));
  if (pool) return h('li', t(`power.inhibit_${pool[2]}`, { pool: pool[1] }));
  const media = /alpha-media|kinolune/i.test(String(i.who || ''));
  if (media) return h('li', `${inhibitorWho(i.who)}: ${t('power.inhibit_playback')}`);
  return h('li', inhibitorWho(i.who), i.why ? [' ', h('span.mono.faint', i.why)] : null);
}

const inhibitorsAlert = (list) => (list.length
  ? alert('warn', t('power.inhibitors'), h('ul', list.map(inhibitorLine)))
  : null);

/** Reboot or power off with the server's one-time confirmation token. */
async function powerAction(ctx, main, action) {
  const reboot = action === 'reboot';
  const path = `/api/v1/power/${action}`;
  const label = reboot ? t('power.reboot') : t('power.poweroff');
  let first;
  try {
    // The first call answers 409 confirmation_required by design: a step, not a task.
    await post(path, undefined, { label, task: false });
    await afterPower(ctx, main, reboot);
    return;
  } catch (e) {
    if (!(e instanceof ApiError) || !e.body || e.body.error !== 'confirmation_required') throw e;
    first = e.body;
  }
  const ok = await confirmDialog({
    title: reboot ? t('node.reboot_q') : t('node.poweroff_q'),
    text: reboot ? t('power.reboot_text') : t('power.poweroff_text'),
    ok: label, danger: true, testid: `confirm-${action}`,
    extra: inhibitorsAlert(first.inhibitors || []),
  });
  if (!ok || !ctx.alive()) return;
  await post(path, { confirm: first.confirm_token }, { label });
  await afterPower(ctx, main, reboot);
}

/**
 * An update request that reboots the server: the server's one-time token first
 * (409 confirmation_required, a step, not a task), then `dialog(first)` asks the
 * person, then the request with the token. False when they said no.
 */
async function confirmedPost(ctx, path, body, dialog, label) {
  // The confirmation the server asks for, or null when it did it at once.
  const ask = async () => {
    try {
      await post(path, body, { label, task: false });
      return null;
    } catch (e) {
      if (!(e instanceof ApiError) || !e.body || e.body.error !== 'confirmation_required') throw e;
      return e.body;
    }
  };
  const work = (x) => JSON.stringify((x.inhibitors || []).map((i) => [i.who, i.why, i.mode]).sort());
  let first = await ask();
  let agreed = null; // the work the person has agreed to interrupt
  while (first && work(first) !== agreed) {
    const until = Date.now() + (first.expires_in || 60) * 1000;
    if (!(await dialog(first)) || !ctx.alive()) return false;
    agreed = work(first);
    // The dialog may stay open longer than the token lives. A new token comes
    // with the work of that moment: when it is other work, ask again.
    if (Date.now() > until - 2000) first = await ask();
  }
  if (!first) return true;
  await post(path, { ...body, confirm: first.confirm_token }, { label });
  return true;
}

async function afterPower(ctx, main, reboot) {
  if (reboot) { await waitReboot(ctx, main, t('power.reboot_going')); return; }
  main.replaceChildren(
    objectHeader({ ctx, level: 'off', levelLabel: levelText('off'), name: ctx.host() || 'Kinolune OS', fact: t('power.poweroff_going') }),
    h('div.content', panel({ title: t('power.poweroff'), testid: 'poweroff' }, h('p', t('power.poweroff_done')))),
  );
}

/** Waits for the machine to come back after a reboot, then reloads (to the login page). */
async function waitReboot(ctx, main, text) {
  const line = h('span', text);
  const row = h('div.row', spinner(), line);
  main.replaceChildren(
    objectHeader({ ctx, level: 'unknown', levelLabel: levelText('unknown'), name: ctx.host() || 'Kinolune OS', fact: t('reboot.title') }),
    h('div.content', panel({ title: t('reboot.title'), testid: 'reboot' }, row, caption(t('reboot.hint')))),
  );
  const id = tasks.start({ label: t('node.task_wait') });
  const back = await waitForService({
    onTick: ({ up, wentDown }) => { line.textContent = !wentDown ? text : up ? t('reboot.back') : t('reboot.down'); },
  });
  if (back) {
    tasks.finish(id);
    location.reload();
    return;
  }
  tasks.finish(id, { error: t('reboot.timeout') });
  row.replaceWith(alert('warn', t('reboot.timeout')));
}

// --- Summary (§4.2) ---------------------------------------------------------------------------

async function summaryTab(content, ctx) {
  content.append(
    healthStrip(ctx),
    h('div.split.even', statusPanel(ctx), noticesPanel(ctx)),
    storagePanel(ctx),
    loadPanel(ctx),
  );
}

/** Focuses the notices panel of this page (the strip's notice links). */
function focusNotices(ev) {
  ev.preventDefault();
  const p = document.querySelector('[data-anchor="notices"]');
  if (p) p.focus();
}

/**
 * The health strip: the same computed health (store.health) as the tree and
 * the header pill, worded as the objects that need attention.
 */
function healthStrip(ctx) {
  const head = h('div.health-head');
  const why = h('div.health-why');
  // Phone (spec §5): the counts as three 44 px links instead of the sentence.
  const cells = h('div.health-cells');
  const el = panel({ testid: 'health', cls: 'health-strip' }, h('div.row.between', head, why), cells);
  // The system source changes on every poll (uptime, load): redraw only when what the strip shows changed.
  let sig = '';
  ctx.watch(['notices', 'services', 'disks', 'storage', 'system'], (s) => {
    const hl = s.health;
    const sys = s.data('system');
    const by = (kind, lv) => hl.problems.filter((p) => p.kind === kind && (!lv || p.level === lv));
    const frags = [];
    const one = (list, all) => (list.length === 1 ? list[0].href : all);
    const svc = by('service');
    if (svc.length) frags.push([tn('node.why_services', svc.length), one(svc, '#/services'), 'services']);
    const failing = by('drive', 'bad');
    if (failing.length) frags.push([tn('node.why_disks_failing', failing.length), one(failing, '#/storage/drives'), 'failing']);
    const wearing = by('drive', 'warn');
    if (wearing.length) frags.push([tn('node.why_disks_wearing', wearing.length), one(wearing, '#/storage/drives'), 'wearing']);
    const pools = by('pool');
    if (pools.length) frags.push([tn('node.why_pools', pools.length), one(pools, '#/storage'), 'pools']);
    const notices = by('notice');
    const media = notices.filter((p) => /^space_/.test(p.item.code) && isMediaPath(p.item.params && p.item.params.path, sys));
    const rest = notices.filter((p) => !media.includes(p));
    if (media.length) frags.push([t('node.why_media_full'), null, 'media']);
    if (rest.length) frags.push([tn('node.why_notices', rest.length), null, 'notices']);

    let level = hl.level;
    let headline;
    if (hl.problems.length) headline = t('node.health_attention');
    else if (hl.failed.length) { level = 'warn'; headline = t('node.health_failed', { n: num(hl.failed.length) }); } else if (!hl.loaded) headline = t('node.health_checking');
    else headline = t('status.ok');
    // The phone's three cells split the same problems the sentence lists (and
    // the pill and the tree count): notices (deduplicated as in store.health),
    // services, storage (drives and pools); together they add up to the total.
    const stor = [...by('drive'), ...pools];
    const storBad = stor.some((p) => p.level === 'bad');
    const next = JSON.stringify([level, headline, frags, hl.problems.length, hl.failed, hl.loaded, notices.length, svc.map((p) => p.href), stor.map((p) => p.href), storBad]);
    if (next === sig) return;
    sig = next;
    el.dataset.level = level;

    keepFocus(el, () => {
      head.replaceChildren(status(level, headline));
      const parts = [];
      frags.forEach(([text, href, kind], i) => {
        if (i) parts.push(' · ');
        const testid = `health-why-${kind}`;
        parts.push(href ? h('a', { href, 'data-testid': testid }, text) : h('a', { href: '#/node', onclick: focusNotices, 'data-testid': testid }, text));
      });
      if (hl.problems.length && hl.failed.length) {
        if (parts.length) parts.push(' · ');
        parts.push(t('node.health_failed', { n: num(hl.failed.length) }));
      }
      if (!hl.problems.length && !hl.failed.length && hl.loaded) parts.push(t('node.health_none'));
      const retry = hl.failed.length
        ? button({ label: t('common.retry'), small: true, testid: 'health-retry', onClick: () => store.refresh(hl.failed) })
        : null;
      why.replaceChildren(...[h('span.health-text', parts), retry].filter(Boolean));
      const cell = (n, lv, label, href, testid, onclick) => h('a.health-cell', { href, onclick, 'data-testid': testid },
        lamp(n ? lv : 'ok'), h('span.health-n.tabular', num(n)), h('span.health-label', label));
      cells.replaceChildren(
        cell(notices.length, notices.some((p) => p.level === 'bad') ? 'bad' : 'warn', t('notice.title'), '#/node', 'health-cell-notices', focusNotices),
        cell(svc.length, 'bad', t('tree.services'), svc.length === 1 ? svc[0].href : '#/services', 'health-cell-services'),
        cell(stor.length, storBad ? 'bad' : 'warn', t('tree.storage'), stor.length === 1 ? stor[0].href : '#/storage', 'health-cell-drives'),
      );
    });
  });
  return el;
}

/** CPU, load, memory, data pool, then the node's facts (two columns on wide screens). */
function statusPanel(ctx) {
  const body = h('div.stack');
  const el = panel({ title: t('node.status'), testid: 'status' }, body);
  const meterRow = (m, text) => {
    m.style.flex = '0 0 120px';
    return h('div.row', m, text);
  };
  ctx.watch(['system', 'storage', 'update', 'history'], (s) => {
    const st = s.get('system');
    if (!st.data) {
      body.replaceChildren(st.error ? errorBox(st.error, () => store.refresh(['system'])) : skeleton({ rows: 4, title: false }));
      return;
    }
    const sys = st.data;
    const inst = sys.install || {};
    const load = sys.load || [];
    const cpus = sys.cpus || 0;
    // CPU usage from the same sample the CPU chart shows (its latest point), so
    // the two never disagree; load per core only until the history is in.
    const hist = ((s.data('history') || {}).points || []).filter((p) => Number.isFinite(p.t) && Number.isFinite(p.cpu));
    const usage = hist.length ? hist[hist.length - 1].cpu : null;
    const cpuFrac = usage !== null ? usage : cpus ? (load[0] || 0) / cpus : 0;
    const cpuLabel = usage !== null ? t('node.cpu') : t('node.cpu_load');
    const cpuText = `${percent(Math.min(cpuFrac, 9.99))} · ${tn('node.cores', cpus)}`;
    const total = sys.memory_total || 0;
    const used = total ? total - (sys.memory_available || 0) : 0;
    const memText = t('node.mem_of', { used: bytes(used), total: bytes(total) });
    const pool = ((s.data('storage') || {}).pools || []).find((p) => p.name === inst.data_pool);
    const cur = (s.data('update') || {}).current_version;
    const fp = sys.tls_fingerprint || '';
    const copy = fp ? copyButton(fp, t('node.tls'), 'tls-copy') : null;
    keepFocus(body, () => body.replaceChildren(
      kv([
        [cpuLabel, meterRow(meter({ value: cpuFrac, label: cpuLabel, valuetext: cpuText }), h('span', { 'data-testid': 'cpu' }, cpuText))],
        load.length ? [t('node.load'), load.slice(0, 3).map((x) => num(x, 2)).join(' · ')] : null,
        total ? [t('node.memory'), meterRow(meter({ value: used / total, label: t('node.memory'), valuetext: memText }), h('span', { 'data-testid': 'ram' }, memText))] : null,
        inst.data_pool ? [t('node.data_pool'), h('span', inst.data_pool,
          inst.data_pool_path ? [' · ', h('span.mono', inst.data_pool_path)] : null,
          pool && pool.size ? ` · ${t('node.free', { free: bytes(pool.free, { zero: true }) })}` : null)] : null,
      ], { testid: 'status-load' }),
      kv([
        [t('node.uptime'), sys.uptime_seconds ? duration(sys.uptime_seconds) : '—'],
        [t('node.kernel'), sys.kernel, { mono: true }],
        [t('node.os'), osName(sys.os_version)],
        cur ? [t('node.image'), h('span', buildText(cur) ? h('span.nowrap', buildText(cur)) : null, buildText(cur) ? ' ' : null, h('span.mono.faint.nowrap', osVersion(cur).build))] : null,
        inst.update_channel ? [t('upd.channel'), channelWord(inst.update_channel)] : null,
        inst.installed_at ? [t('node.installed'), h('span.nowrap', date(inst.installed_at))] : null,
        fp ? [t('node.tls'), h('span.row', h('span.mono', { title: fp }, fp.length > 20 ? `${fp.slice(0, 11)}…${fp.slice(-5)}` : fp), copy)] : null,
      ], { two: true, testid: 'status-facts' }),
    ));
  });
  return el;
}

/** Notice wording by code (spec §4.2): title nodes, body text, raw details, an optional link. */
function noticeWords(n, s) {
  const p = n.params || {};
  switch (n.code) {
    case 'disk_smart': {
      const d = driveByDevice(s.data('disks'), p.disk);
      const model = d ? driveName(d) : stripDev(p.disk) || '—';
      return { title: [t('node.n_smart_title', { model })], body: t('node.n_smart_text'), details: p.message || '' };
    }
    case 'space_low':
    case 'space_full': {
      const name = isMediaPath(p.path, s.data('system')) ? t('node.media_library') : h('span.mono', p.path || '—');
      const fb = Number(p.free_bytes);
      const free = p.free_bytes !== undefined && p.free_bytes !== '' && Number.isFinite(fb) ? bytes(fb, { zero: true }) : (p.free || '—');
      return { title: fill(t('node.n_space_title'), { name }), body: t('node.n_space_text', { percent: Number.isFinite(parseFloat(p.percent)) ? percent(parseFloat(p.percent) / 100) : '—', free }) };
    }
    case 'scrub_errors': {
      const units = ((s.data('services') || {}).services || []).map((u) => u.name);
      return {
        title: [t('notice.scrub_errors.title', { pool: p.pool || '—' })],
        body: t('node.n_scrub_text', { errors: p.errors || '—' }),
        link: units.includes('alpha-scrub.service') ? '#/services/alpha-scrub.service/journal' : null,
      };
    }
    case 'raid_disk_failed':
      return { title: [t('notice.raid_disk_failed.title', { array: p.array || '—' })], body: t('notice.raid_disk_failed.text', { disk: stripDev(p.disk) || '—' }) };
    case 'raid_degraded':
      return { title: [t('notice.raid_degraded.title', { array: p.array || '—' })], body: t('notice.raid_degraded.text') };
    case 'raid_rebuilt':
      return { title: [t('notice.raid_rebuilt.title', { array: p.array || '—' })], body: t('notice.raid_rebuilt.text') };
    case 'ups_on_battery': case 'ups_power_back': case 'ups_shutdown': case 'ups_battery_old': case 'ups_lost':
      return { title: [t(`notice.${n.code}.title`)], body: t(`notice.${n.code}.text`, { charge: p.charge || '—', minutes: p.minutes || '—' }) };
    case 'disk_check_failed':
      return { title: [t('notice.disk_check_failed.title', { disk: p.disk || '—' })], body: t('notice.disk_check_failed.text'), link: '#/storage' };
    case 'spare_used': case 'spare_failed':
      return { title: [t(`notice.${n.code}.title`, { pool: p.pool || '—' })], body: t(`notice.${n.code}.text`, { disk: p.disk || '—' }), link: '#/storage' };
    case 'pool_change':
      return { title: [t('notice.pool_change.title', { pool: p.pool || '—' })], body: t('notice.pool_change.text'), link: '#/storage' };
    case 'archive_degraded':
      return { title: [t('notice.archive_degraded.title', { pool: p.pool || '—' })], body: t('notice.archive_degraded.text'), link: '#/storage' };
    case 'archive_held':
      return { title: [t('notice.archive_held.title', { pool: p.pool || '—', files: num(Number(p.files) || 0) })], body: t('notice.archive_held.text', { files: num(Number(p.files) || 0) }), link: '#/storage' };
    case 'archive_lost':
      return { title: [t('notice.archive_lost.title', { pool: p.pool || '—', files: num(Number(p.files) || 0) })], body: t('notice.archive_lost.text', { files: num(Number(p.files) || 0) }), link: '#/storage' };
    case 'archive_failed':
      return { title: [t('notice.archive_failed.title', { pool: p.pool || '—' })], body: t('notice.archive_failed.text', { error: p.error || '—' }), link: '#/storage' };
    case 'no_reserve':
      return { title: [t('notice.no_reserve.title', { pool: p.pool || '—' })], body: t('notice.no_reserve.text'), link: '#/backups' };
    case 'snapshot_failed':
      return { title: [t('notice.snapshot_failed.title', { pool: p.pool || '—' })], body: t('notice.snapshot_failed.text'), details: p.error, link: '#/backups' };
    case 'snapshots_pruned':
      return { title: [t('notice.snapshots_pruned.title', { pool: p.pool || '—' })], body: t('notice.snapshots_pruned.text', { count: p.count || '—' }), link: '#/backups' };
    case 'snapshots_floor':
      return { title: [t('notice.snapshots_floor.title', { pool: p.pool || '—', percent: p.percent || '—' })], body: t('notice.snapshots_floor.text'), link: '#/backups' };
    case 'mass_change':
      return { title: [t('notice.mass_change.title', { pool: p.pool || '—' })], body: t('notice.mass_change.text', { percent: p.percent || '—', files: p.files || '—' }), link: `#/backups/versions/${encodeURIComponent(p.pool)}/${encodeURIComponent(p.subvolume)}` };
    case 'pool_full_of_files':
      return { title: [t('notice.pool_full_of_files.title', { pool: p.pool || '—', percent: p.percent || '—' })], body: t('notice.pool_full_of_files.text'), link: '#/backups' };
    case 'clock_wrong':
      return { title: [t('notice.clock_wrong.title', { now: p.now || '—' })], body: t('notice.clock_wrong.text', { last: p.last || '—' }), link: '#/backups' };
    case 'backup_key_waits':
      return { title: [t('notice.backup_key_waits.title', { name: p.name || '—' })], body: t('notice.backup_key_waits.text'), link: `#/backups/to/${encodeURIComponent(p.id)}` };
    case 'backup_failed':
      return { title: [t('notice.backup_failed.title', { name: p.name || '—' })], body: t('notice.backup_failed.text'), details: p.error, link: `#/backups/to/${encodeURIComponent(p.id)}` };
    case 'backup_stale':
      return { title: [t('notice.backup_stale.title', { name: p.name || '—' })], body: t('notice.backup_stale.text', { last: p.last || '—' }), link: `#/backups/to/${encodeURIComponent(p.id)}` };
    case 'backup_check_failed':
      return { title: [t('notice.backup_check_failed.title', { name: p.name || '—' })], body: t('notice.backup_check_failed.text'), details: p.error, link: `#/backups/to/${encodeURIComponent(p.id)}` };
    case 'backup_disk_done':
      return { title: [t('notice.backup_disk_done.title', { name: p.name || '—' })], body: t('notice.backup_disk_done.text') };
    case 'restore_done':
      return { title: [t('notice.restore_done.title', { name: p.name || '—' })], body: t('notice.restore_done.text', { files: p.files || '—', where: p.where || '—' }) };
    case 'restore_failed':
      return { title: [t('notice.restore_failed.title', { name: p.name || '—' })], body: t('notice.restore_failed.text'), details: p.error, link: '#/backups' };
    default:
      return { title: [t('node.n_other')], body: '' };
  }
}

const RANK = { critical: 0, warning: 1, info: 2 };

function noticesPanel(ctx) {
  let showAll = false;
  let draw = () => {};
  const more = button({ label: t('node.show_all', { n: 0 }), kind: 'ghost', small: true, testid: 'notices-more', onClick: () => { showAll = !showAll; draw(store); } });
  more.hidden = true;
  const box = h('div.stack.tight');
  const el = panel({ title: t('notice.title'), anchor: 'notices', testid: 'notices-panel', tools: more }, box);
  // Redraw only when the words shown changed (the system source changes on every poll),
  // and keep each notice's "Details" disclosure open across redraws.
  let sig = '';
  const openDetails = new Set();

  const dismiss = async (n, title) => {
    await post(`/api/v1/notices/${encodeURIComponent(n.id)}/read`, undefined, { label: t('node.task_dismiss', { title }) });
    await store.refresh(['notices']);
  };

  draw = (s) => {
    const st = s.get('notices');
    if (!st.data) {
      box.replaceChildren(st.error ? errorBox(st.error, () => store.refresh(['notices'])) : skeleton({ rows: 3, title: false }));
      more.hidden = true;
      sig = '';
      return;
    }
    const unread = (st.data.notices || []).filter((n) => !n.read)
      .sort((a, b) => (RANK[a.level] ?? 3) - (RANK[b.level] ?? 3) || String(b.last).localeCompare(String(a.last)));
    more.hidden = unread.length <= NOTICES_SHOWN;
    more.querySelector('.label').textContent = showAll ? t('node.show_less') : t('node.show_all', { n: num(unread.length) });
    if (!unread.length) {
      if (sig === 'none') return;
      sig = 'none';
      keepFocus(el, () => box.replaceChildren(empty(t('node.notices_none'))));
      return;
    }
    const shown = showAll ? unread : unread.slice(0, NOTICES_SHOWN);
    const words = shown.map((n) => [n, noticeWords(n, s)]);
    const next = JSON.stringify(words.map(([n, w]) => [n.id, n.level, n.code, n.last, n.count, textOf(w.title), w.body, w.details, w.link]));
    if (next === sig) return;
    sig = next;
    keepFocus(el, () => box.replaceChildren(h('ul.notice-list', { 'data-testid': 'notices' }, words.map(([n, w]) => {
      const title = textOf(w.title);
      const lv = levels.notice(n);
      let disclosure = null;
      if (w.details) {
        disclosure = h('details', { open: openDetails.has(n.id) },
          h('summary.caption', { 'data-testid': `notice-details-${n.id}` }, t('node.details')), h('p.caption.mono', w.details));
        disclosure.addEventListener('toggle', () => { if (disclosure.open) openDetails.add(n.id); else openDetails.delete(n.id); });
      }
      return h('li.notice-row.row', { 'data-notice': n.code, 'data-key': n.id },
        lamp(lv, levelText(lv)),
        h('div.notice-text.stack.tight',
          h('div.notice-title', w.title),
          w.body ? h('div.caption', w.body) : null,
          disclosure,
          w.link ? h('a.caption', { href: w.link, 'data-testid': `notice-log-${n.id}` }, w.link.startsWith('#/backups') ? t('notice.open') : t('node.open_log')) : null),
        h('span.spacer'),
        h('span.muted.tabular', { title: dateTime(n.last) }, when(n.last), n.count > 1 ? ` · ${t('notice.count', { n: num(n.count) })}` : null),
        menuButton({
          label: t('common.actions_for', { name: title }), icon: 'more', iconOnly: true, testid: `notice-menu-${n.id}`,
          items: [{ label: t('notice.read'), testid: 'notice-read', onSelect: () => dismiss(n, title) }],
        }));
    }))));
  };
  ctx.watch(['notices', 'disks', 'services', 'system'], (s) => draw(s));
  return el;
}

/** Pools and drives in one table; rows open their objects (replaces the drive bay cards). */
function storagePanel(ctx) {
  const tbl = table({
    testid: 'node-storage', label: t('node.storage'),
    columns: [
      { key: 'name', label: t('node.col_name'), render: (r) => h('span', r.name, r.tag ? [' ', tag(r.tag)] : null) },
      { key: 'state', label: t('node.col_state'), status: true, render: (r) => status(r.level, r.word) },
      { key: 'used', label: t('node.col_used'), meta: false, render: (r) => r.used },
      { key: 'free', label: t('node.col_free'), num: true, render: (r) => r.free, meta: (r) => (r.free === '—' ? null : t('common.free_meta', { v: r.free })) },
      { key: 'temp', label: t('node.col_temp'), num: true, opt: true, render: (r) => r.temp },
    ],
    rows: [], key: (r) => r.key, href: (r) => r.href, empty: t('node.storage_none'),
  });
  const el = panel({ title: t('node.storage'), testid: 'storage', tools: h('a', { href: '#/storage' }, t('node.all')) }, tbl);
  const setError = slotBefore(el, tbl);
  ctx.watch(['storage', 'disks'], (s) => {
    const sg = s.get('storage');
    const dk = s.get('disks');
    const rows = [];
    for (const p of ((sg.data && sg.data.pools) || [])) {
      const frac = p.size ? 1 - (p.free || 0) / p.size : 0;
      rows.push({
        key: `pool:${p.name}`, href: `#/storage/pool/${encodeURIComponent(p.name)}`, name: p.title || p.name, tag: t('node.pool_tag'),
        level: levels.pool(p), word: poolWord(p),
        used: p.size ? meter({ value: frac, label: t('node.used_of', { name: p.name }), valuetext: t('node.used_text', { p: percent(frac), free: bytes(p.free, { zero: true }) }) }) : '—',
        free: p.size ? bytes(p.free, { zero: true }) : '—', temp: '—',
      });
    }
    for (const a of ((sg.data && sg.data.archives) || [])) {
      const frac = a.size ? 1 - (a.free || 0) / a.size : 0;
      rows.push({
        key: `archive:${a.name}`, href: `#/storage/archive/${encodeURIComponent(a.name)}`, name: a.title || a.name, tag: t('archive.title_one'),
        level: levels.archive(a), word: archiveWord(a),
        used: a.size ? meter({ value: frac, label: t('node.used_of', { name: a.name }), valuetext: t('node.used_text', { p: percent(frac), free: bytes(a.free, { zero: true }) }) }) : '—',
        free: a.size ? bytes(a.free, { zero: true }) : '—', temp: '—',
      });
    }
    for (const d of ((dk.data && dk.data.drives) || [])) {
      const hl = d.health || {};
      rows.push({
        key: `drive:${d.id}`, href: `#/storage/drive/${encodeURIComponent(d.id)}`, name: driveName(d), tag: d.system ? t('node.system_tag') : null,
        level: levels.drive(d), word: driveWord(d),
        used: d.system ? t('node.used_system') : '—', free: '—',
        temp: Number.isFinite(hl.temperature_c) && hl.temperature_c > 0 ? `${num(hl.temperature_c)} °C` : '—',
      });
    }
    const errs = [['storage', sg], ['disks', dk]].filter(([, x]) => x.error && !x.data);
    setError(errs.length ? errorBox(errs[0][1].error, () => store.refresh(errs.map(([k]) => k))) : null);
    tbl.update(rows);
  });
  return el;
}

/** The four resource charts of the last hour, one shared axis under them. */
function loadPanel(ctx) {
  const now = { cpu: h('span.muted.tabular', { 'data-testid': 'cpu-now' }), mem: h('span.muted.tabular'), net: h('span.muted.tabular'), disk: h('span.muted.tabular') };
  const charts = {
    cpu: chart({ series: [{ key: 'cpu', label: t('graph.cpu') }], fmt: (v) => percent(v || 0), max: 1, title: t('node.g_cpu'), testid: 'graph-cpu' }),
    mem: chart({ series: [{ key: 'mem_used', label: t('graph.used') }], fmt: (v) => bytes(v || 0, { zero: true }), title: t('node.g_mem'), testid: 'graph-ram' }),
    net: chart({ series: [{ key: 'net_tx', label: t('graph.out') }, { key: 'net_rx', label: t('graph.in') }], fmt: (v) => rate(v || 0), title: t('node.g_net'), testid: 'graph-net' }),
    disk: chart({ series: [{ key: 'disk_read', label: t('graph.read') }, { key: 'disk_write', label: t('graph.write') }], fmt: (v) => rate(v || 0), title: t('node.g_disk'), testid: 'graph-disk' }),
  };
  // Phone (spec §5): compact sparklines; the title opens the full chart in a sheet.
  let lastPts = [];
  let lastMax = {};
  const specs = {
    cpu: { series: [{ key: 'cpu', label: t('graph.cpu') }], fmt: (v) => percent(v || 0) },
    mem: { series: [{ key: 'mem_used', label: t('graph.used') }], fmt: (v) => bytes(v || 0, { zero: true }) },
    net: { series: [{ key: 'net_tx', label: t('graph.out') }, { key: 'net_rx', label: t('graph.in') }], fmt: (v) => rate(v || 0) },
    disk: { series: [{ key: 'disk_read', label: t('graph.read') }, { key: 'disk_write', label: t('graph.write') }], fmt: (v) => rate(v || 0) },
  };
  const openSheet = (title, k) => {
    const big = chart({ ...specs[k], title, height: 140, axis: true, testid: `graph-sheet-${k}` });
    big.update({ points: lastPts, max: lastMax[k] });
    dialog({ title, body: h('div.stack', h('span.muted.tabular', now[k].textContent), big), buttons: [{ label: t('common.close') }], testid: 'graph-sheet' });
  };
  const cell = (title, k) => {
    const phone = ctx.isPhone();
    const head = phone ? h('button.linkish.chart-open', { type: 'button', onclick: () => openSheet(title, k) }, title) : h('span', title);
    const c = h('div.stack.tight.chart-cell', h('div.chart-head', head, now[k]), charts[k]);
    if (phone) c.addEventListener('click', (ev) => { if (!ev.target.closest('button')) openSheet(title, k); });
    return c;
  };
  const grid = h('div.grid-4', cell(t('node.g_cpu'), 'cpu'), cell(t('node.g_mem'), 'mem'), cell(t('node.g_net'), 'net'), cell(t('node.g_disk'), 'disk'));
  // No shared time axis under the row: each chart covers the whole period,
  // which the panel title names ("Load, last hour").
  const el = panel({ title: t('node.load_hour'), testid: 'load' }, grid);
  const title = el.querySelector('h2');
  const setError = slotBefore(grid.parentNode, grid);
  ctx.watch(['history', 'system'], (s) => {
    const st = s.get('history');
    const sys = s.data('system') || {};
    const pts = ((st.data && st.data.points) || []).filter((p) => Number.isFinite(p.t));
    setError(st.error && !st.data ? errorBox(st.error, () => store.refresh(['history'])) : null);
    const last = pts[pts.length - 1] || {};
    lastPts = pts;
    lastMax = { cpu: 1, mem: sys.memory_total || last.mem_total };
    charts.cpu.update({ points: pts, max: 1 });
    charts.mem.update({ points: pts, max: sys.memory_total || last.mem_total });
    charts.net.update({ points: pts });
    charts.disk.update({ points: pts });
    if (!pts.length) {
      for (const n of Object.values(now)) n.textContent = '';
      title.textContent = t('node.load_hour');
      return;
    }
    now.cpu.textContent = percent(last.cpu || 0);
    // Memory "now" comes from the same sample as the Status panel (system), so both say the same figure.
    const memUsed = sys.memory_total ? sys.memory_total - (sys.memory_available || 0) : last.mem_used;
    now.mem.textContent = t('node.mem_of', { used: bytes(memUsed, { zero: true }), total: bytes(sys.memory_total || last.mem_total) });
    now.net.textContent = `↑ ${rate(last.net_tx || 0)}  ↓ ${rate(last.net_rx || 0)}`;
    now.disk.textContent = `${t('node.io_r')} ${rate(last.disk_read || 0)} · ${t('node.io_w')} ${rate(last.disk_write || 0)}`;
    const mins = pts.length > 1 ? Math.max(1, Math.round((last.t - pts[0].t) / 60000)) : 0;
    title.textContent = !mins || mins >= 55 ? t('node.load_hour') : tn('node.load_min', mins);
    for (const n of Object.values(now)) n.title = n.textContent;
  });
  return el;
}

// --- Updates (§4.3) ---------------------------------------------------------------------------

const rawVersion = (d) => (d ? d.version || (d.digest || '').slice(0, 19) : '');
/** The same inside a sentence. */
const shownVersion = (d) => (d && d.version ? osFullName(d.version) : rawVersion(d));
const refreshUpdate = () => store.refresh(['update', 'updateStatus']);

const UPD_LEVEL = { 'up-to-date': 'ok', available: 'warn', downloaded: 'warn', staged: 'warn', 'rollback-queued': 'warn' };
const stateWord = (s) => ({
  'up-to-date': t('upd.state.up-to-date'), available: t('upd.state.available'), downloaded: t('upd.state.downloaded'),
  staged: t('upd.state.staged'), 'rollback-queued': t('upd.state.rollback-queued'),
}[s] || t('upd.state.unknown'));
const opRunning = (k) => ({
  check: t('node.op_check'), download: t('node.op_download'), apply: t('node.op_apply'), switch: t('node.op_switch'), rollback: t('node.op_rollback'),
}[k] || t('node.op_other'));
const opName = (k) => ({
  check: t('upd.op.check'), download: t('upd.op.download'), apply: t('upd.op.apply'), switch: t('upd.op.switch'), rollback: t('upd.op.rollback'),
}[k] || k || '');
const resultWord = (r) => ({ pending: t('upd.result.pending'), booted: t('upd.result.booted'), 'not-booted': t('upd.result.not-booted') }[r] || r || '');

/** Inhibitors that a reboot for an update would interrupt (films playing…). */
const updateInhibitors = (list) => inhibitorsAlert((list || [])
  .filter((i) => i.mode === 'block' || /alpha|kinolune|media/i.test(`${i.who} ${i.why}`)));

/**
 * The page's in-flight update request. busy() only guards one button element,
 * and the status panel is rebuilt on every status change: from the click until
 * the status shows the agent's operation (or 3 s after the answer) every
 * action is built held (aria-disabled), and a second request is never sent.
 */
function updateGuard(ctx) {
  let posting = false;
  let until = 0;
  let timer = 0;
  let key = '';
  const redraw = () => { if (ctx.alive()) store.touch(['updateStatus']); };
  ctx.onCleanup(() => clearTimeout(timer));
  return {
    busy: () => posting || Date.now() < until,
    /** Which action the running request (or its hold) belongs to: 'check', 'download', … */
    active: () => (posting || Date.now() < until ? key : ''),
    /** The status now shows an operation (or its end): the hold is no longer needed. */
    seen: (op) => { if (op) until = 0; },
    /** Runs one update request; a second one while it (or its hold) lasts is a no-op. */
    run: (fn, k = '') => async () => {
      if (posting || Date.now() < until) return;
      key = k;
      // No redraw here: the clicked button keeps focus (it is aria-busy); any
      // rebuild from now on draws every action held.
      posting = true;
      let sent = true;
      try { sent = (await fn()) !== false; } finally {
        posting = false;
        if (sent) {
          until = Date.now() + 3000;
          clearTimeout(timer);
          timer = setTimeout(redraw, 3050);
        }
        redraw();
      }
    },
  };
}

async function updatesTab(content, ctx, main) {
  const top = h('div.stack');
  const settings = updateSettings();
  const guard = updateGuard(ctx);
  content.append(top, settings.el);
  ctx.watch(['updateStatus'], (s) => {
    const st = s.get('updateStatus');
    if (!st.data) {
      top.className = 'stack';
      top.replaceChildren(panel({ title: t('node.upd_title'), testid: 'upd-panel' },
        st.error ? errorBox(st.error, () => refreshUpdate()) : skeleton({ rows: 5, title: false })));
      return;
    }
    keepFocus(top, () => {
      guard.seen(st.data.update && st.data.update.operation);
      const [status, notes] = updatePanels(ctx, main, st.data, st.error, guard);
      top.className = notes ? 'split' : 'stack';
      top.replaceChildren(...[status, notes].filter(Boolean));
    });
    settings.sync(st.data.settings || {});
  });
}

const releasesLink = () => h('a', { href: RELEASES_URL, target: '_blank', rel: 'noopener noreferrer' }, t('upd.notes'), ' ', icon('external', 'trail'));

function updatePanels(ctx, main, s, error, guard) {
  const u = s.update || {};
  const op = u.operation;
  const state = u.state || 'unknown';
  const canInstall = ['available', 'downloaded', 'staged'].includes(state);
  const target = shownVersion(u.available) || shownVersion(s.staged);
  // A running operation, or our own request still on its way to becoming one.
  const busyOp = Boolean(op) || guard.busy();

  const check = async () => {
    await post('/api/v1/system/update/check', undefined, { label: t('node.task_check') });
    toast(t('upd.checking'), 'info');
    await refreshUpdate();
  };
  const download = async () => {
    await post('/api/v1/system/update/download', undefined, { label: t('node.task_download', { v: target }) });
    toast(t('upd.downloading'), 'info');
    await refreshUpdate();
  };
  const applyNow = async () => {
    const ok = await confirmedPost(ctx, '/api/v1/system/update/apply', { when: 'now' }, (first) => confirmDialog({
      title: t('node.apply_q', { v: target }), text: t('upd.apply_now_text'), ok: t('upd.apply_now_ok'),
      extra: updateInhibitors(first.inhibitors), testid: 'confirm-apply',
    }), t('node.task_apply', { v: target }));
    if (!ok) return false; // nothing started: no hold
    await waitReboot(ctx, main, t('upd.applying'));
  };
  const applyWindow = async () => {
    await post('/api/v1/system/update/apply', { when: 'maintenance' }, { label: t('node.task_apply_window', { v: target }) });
    toast(t('upd.scheduled'), 'ok');
    await refreshUpdate();
  };
  const cancelWindow = async () => {
    await del('/api/v1/system/update/apply', undefined, { label: t('node.task_cancel_window') });
    toast(t('common.done'), 'ok');
    await refreshUpdate();
  };
  const rollback = async () => {
    const to = shownVersion(s.rollback) || '—';
    const ok = await confirmedPost(ctx, '/api/v1/system/update/rollback', { reboot: true }, (first) => confirmDialog({
      title: t('node.rollback_q', { v: to }), text: t('upd.rollback_text', { v: to }), ok: t('upd.rollback_ok'), danger: true,
      extra: updateInhibitors(first.inhibitors), testid: 'confirm-rollback',
    }), t('node.task_rollback', { v: to }));
    if (!ok) return false; // nothing started: no hold
    await waitReboot(ctx, main, t('upd.rolling_back'));
  };
  const [checkG, downloadG, applyNowG, applyWindowG, cancelWindowG, rollbackG] = [
    [check, 'check'], [download, 'download'], [applyNow, 'apply'], [applyWindow, 'window'], [cancelWindow, 'window'], [rollback, 'rollback'],
  ].map(([fn, k]) => guard.run(fn, k));
  // While a request or an operation runs, every action is held (aria-disabled:
  // it keeps focus and a click does nothing), never `disabled`, so a rebuild
  // never drops the keyboard focus. The action that is running shows its spinner.
  const running = guard.active() || (op && ({ check: 'check', download: 'download', apply: 'apply', switch: 'apply', rollback: 'rollback' }[op.kind] || 'other')) || '';
  const hold = (k) => ({ held: busyOp, busyNow: busyOp && running === k });

  // One primary step at a time: download, then install. "Install now" stays
  // reachable before the download (the agent downloads first).
  // Phone (spec §5): status and versions first, then one full-width primary for
  // the next step; everything else (Roll back included) goes in the ⋯ sheet.
  const phone = isPhone();
  const acts = [];
  let next = null;
  // A primary is drawn while busy only when it is the one running (it keeps
  // its focus and shows the spinner); the others come back when the step ends.
  const shows = (k) => !busyOp || running === k;
  if (phone) {
    if (state === 'available' && shows('download')) next = button({ label: t('upd.download'), icon: 'download', kind: 'primary', testid: 'upd-download', onClick: downloadG, ...hold('download') });
    else if (canInstall && shows('apply')) next = button({ label: t('upd.apply_now'), kind: 'primary', testid: 'upd-apply', onClick: applyNowG, ...hold('apply') });
    else if (!canInstall && shows('check')) next = button({ label: t('upd.check'), icon: 'refresh', kind: 'primary', testid: 'upd-check', onClick: checkG, ...hold('check') });
    if (next) next.classList.add('block');
  } else if (state === 'available') {
    if (shows('download')) acts.push(button({ label: t('upd.download'), icon: 'download', kind: 'primary', testid: 'upd-download', onClick: downloadG, ...hold('download') }));
    if (shows('apply')) acts.push(button({ label: t('upd.apply_now'), testid: 'upd-apply', onClick: applyNowG, ...hold('apply') }));
  } else if (canInstall && shows('apply')) {
    acts.push(button({ label: t('upd.apply_now'), kind: 'primary', testid: 'upd-apply', onClick: applyNowG, ...hold('apply') }));
  }
  // The state can move on while the step runs (available → downloaded during a
  // download): the running primary stays drawn (busy) until the step ends, so
  // the focus it holds is never dropped.
  const runningPrimary = () => (running === 'download'
    ? button({ label: t('upd.download'), icon: 'download', kind: 'primary', testid: 'upd-download', onClick: downloadG, ...hold('download') })
    : running === 'apply' ? button({ label: t('upd.apply_now'), kind: 'primary', testid: 'upd-apply', onClick: applyNowG, ...hold('apply') }) : null);
  if (busyOp && phone && !next) { next = runningPrimary(); if (next) next.classList.add('block'); }
  if (busyOp && !phone && !acts.length) { const b = runningPrimary(); if (b) acts.push(b); }
  const menu = menuButton({
    label: t('node.upd_more'), icon: 'more', iconOnly: true, testid: 'upd-more',
    items: [
      phone && state === 'available' ? { label: t('upd.apply_now'), testid: 'upd-apply-menu', disabled: busyOp, onSelect: applyNowG } : null,
      canInstall && !u.pending_apply ? { label: t('upd.apply_window'), testid: 'upd-apply-window', disabled: busyOp, onSelect: applyWindowG } : null,
      u.pending_apply ? { label: t('upd.cancel_window'), testid: 'upd-cancel-window', disabled: busyOp, onSelect: cancelWindowG } : null,
      phone && next && next.dataset.testid === 'upd-check' ? null : { label: t('upd.check'), testid: 'upd-check-menu', disabled: busyOp, onSelect: checkG },
      phone && s.rollback ? { label: t('upd.rollback'), danger: true, testid: 'upd-rollback', disabled: busyOp, onSelect: rollbackG } : null,
    ].filter(Boolean),
  });

  // While the agent works, its step is the status line (spec §4.3): the state
  // word it is moving away from would contradict it ("downloaded" during a download).
  const prog = op ? Number(op.progress) : NaN;
  const frac = Number.isFinite(prog) ? (prog > 1 ? prog / 100 : prog) : null;
  const stateRow = h('div.row', { 'data-testid': 'upd-state', 'data-state': state },
    op ? h('span.status', { 'data-testid': 'upd-op' }, spinner(), h('span', opRunning(op.kind)),
      frac !== null ? h('span.muted.tabular', percent(frac)) : null)
      : status(UPD_LEVEL[state] || 'unknown', stateWord(state)),
    !op && u.pending_apply ? tag(t('upd.pending')) : null,
    h('span.spacer'), acts, menu);
  const opBar = op && frac !== null
    ? meter({ value: frac, warnAt: 2, badAt: 2, label: opRunning(op.kind), valuetext: percent(frac) }) : null;

  /** Visible: "0.1.0-alpha.1 · build 18 Dec 2026"; beside it the build id in mono. */
  const version = (rawV, testid) => {
    const { release, build } = osVersion(rawV);
    const text = [release, buildText(rawV)].filter(Boolean).join(' · ');
    return h('span', text || null, text ? ' ' : null, h('span.mono.faint', { 'data-testid': testid, title: t('node.image') }, build || '—'));
  };
  const cur = (s.booted && s.booted.version) || u.current_version || s.os_version || '';
  const la = s.last_apply;

  const facts = kv([
    [t('upd.current'), version(cur, 'upd-current')],
    u.available ? [t('upd.available'), version(rawVersion(u.available), 'upd-available')] : null,
    s.staged && rawVersion(s.staged) !== rawVersion(u.available) ? [t('upd.staged'), version(rawVersion(s.staged), 'upd-staged')] : null,
    s.rollback ? [t('upd.previous'), h('span.row', version(rawVersion(s.rollback), 'upd-previous'),
      phone ? null : button({ label: t('upd.rollback'), icon: 'undo', kind: 'danger', small: true, testid: 'upd-rollback', onClick: rollbackG, ...hold('rollback') }))] : null,
    [t('upd.channel'), channelWord(s.settings && s.settings.channel)],
    [t('upd.last_check'), h('span.row', h('span', dateTime(u.last_check)),
      phone ? null : button({ label: t('node.check_now'), icon: 'refresh', small: true, testid: 'upd-check', onClick: checkG, ...hold('check') }))],
    s.next_window ? [t('upd.next_window'), dateTime(s.next_window)] : null,
    la ? [t('upd.last_apply'), [shownVersion(la), dateTime(la.at), resultWord(la.result)].filter(Boolean).join(' · ')] : null,
  ]);

  const errAlert = u.last_error ? alert('bad', `${opName(u.last_error.op)}: ${updErrText(u.last_error)}`) : null;
  if (errAlert) errAlert.setAttribute('data-testid', 'upd-error');

  const notes = (u.rollout && u.rollout.notes) || {};
  const noteText = notes[currentLang()] || notes.en || Object.values(notes)[0] || '';
  const whatsNew = u.available && noteText
    ? panel({ title: t('upd.whats_new', { v: shownVersion(u.available) }), tools: releasesLink(), testid: 'upd-whats-new' },
      h('p', { 'data-testid': 'upd-notes' }, noteText),
      u.rollout.size ? caption(t('upd.size', { size: bytes(u.rollout.size) })) : null)
    : null;

  const statusPanel = panel({ title: t('node.upd_title'), testid: 'upd-panel', tools: whatsNew ? null : releasesLink() },
    error ? alert('warn', errText(error)) : null,
    stateRow,
    opBar,
    facts,
    next,
    errAlert,
    s.bootc_error ? alert('warn', s.bootc_error) : null,
    state === 'rollback-queued' ? alert('warn', t('upd.rollback_queued')) : null,
    u.failed && u.available ? alert('warn', t('upd.failed', { v: shownVersion(u.available) })) : null,
    u.older ? caption(t('upd.older', { v: shownVersion(u.older) })) : null,
    caption(t('upd.about_text')));
  return [statusPanel, whatsNew];
}

/**
 * The settings form, built once: polls only fill it while it is untouched
 * (not dirty, not focused). Save stays disabled until something changed.
 */
function updateSettings() {
  let base = null;
  const channel = select({ options: [{ value: 'stable', label: t('upd.channel.stable') }, { value: 'beta', label: t('upd.channel.beta') }], testid: 'upd-channel', disabled: true });
  const auto = select({ options: [{ value: 'off', label: t('upd.auto.off') }, { value: 'download', label: t('upd.auto.download') }, { value: 'install', label: t('upd.auto.install') }], testid: 'upd-auto', disabled: true });
  const win = h('input', { placeholder: '03:00-05:00', autocomplete: 'off', spellcheck: 'false', 'data-testid': 'upd-window', disabled: true });
  const fWin = field({ label: t('upd.window'), control: win });
  const current = () => ({ channel: channel.value, auto: auto.value, window: win.value.trim() });
  const dirty = () => Boolean(base) && ['channel', 'auto', 'window'].some((k) => current()[k] !== base[k]);
  let save = null;
  // Save is held (aria-disabled) while nothing changed, never `disabled`: it
  // keeps the focus it has right after a save.
  const isHeld = () => save.getAttribute('aria-disabled') === 'true';
  const onEdit = () => {
    if (!save || save.getAttribute('aria-busy') === 'true') return;
    if (dirty()) save.removeAttribute('aria-disabled'); else save.setAttribute('aria-disabled', 'true');
  };
  save = button({
    label: t('common.save'), kind: 'primary', testid: 'upd-save', held: true,
    onClick: async () => {
      const now = current();
      const body = {};
      for (const k of ['channel', 'auto', 'window']) if (now[k] !== base[k]) body[k] = now[k];
      if (!Object.keys(body).length) return;
      fWin.setError('');
      if ('window' in body && body.window && !/^\d{2}:\d{2}-\d{2}:\d{2}$/.test(body.window)) { fWin.setError(t('node.window_bad')); return; }
      if (body.channel && !(await confirmDialog({ title: t('node.channel_q'), text: t('upd.channel_text'), ok: t('node.channel_ok', { c: channelWord(body.channel) }) }))) return;
      try {
        await put('/api/v1/system/update/settings', body, { label: t('node.task_upd_settings') });
      } catch (e) {
        if (e instanceof ApiError && e.code === 'bad_request' && 'window' in body) { fWin.setError(t('node.window_bad')); return; }
        throw e;
      }
      base = now;
      toast(t('common.saved'), 'ok');
      try { await refreshUpdate(); } finally { setTimeout(onEdit, 0); } // after busy() has restored the button
    },
  });
  for (const c of [channel, auto, win]) { c.addEventListener('input', onEdit); c.addEventListener('change', onEdit); }
  const form = h('form.stack', { onsubmit: (ev) => { ev.preventDefault(); if (!isHeld()) save.click(); } },
    h('div.form-row',
      field({ label: t('upd.channel'), control: channel }),
      field({ label: t('node.upd_auto'), control: auto }),
      fWin),
    h('div.row', caption(t('upd.settings_hint')), h('span.spacer'), save));
  const el = panel({ title: t('upd.settings'), testid: 'upd-settings' }, form);
  return {
    el,
    sync(st) {
      const next = { channel: st.channel || 'stable', auto: st.auto || 'off', window: st.window || '' };
      if (base && (dirty() || form.contains(document.activeElement))) return;
      channel.value = next.channel;
      auto.value = next.auto;
      win.value = next.window;
      base = next;
      for (const c of [channel, auto, win]) c.disabled = false;
      onEdit();
    },
  };
}

// --- Users (§4.5) -----------------------------------------------------------------------------

/**
 * A dialog that asks for the change and the administrator's own password at
 * once; a wrong password stays in the dialog under its field.
 */
function adminForm({ title, intro, fields = [], submit, run, conflict }) {
  return formDialog({
    title, intro, testid: 'user-dialog', submit,
    fields: [...fields, {
      name: 'admin_password', label: t('users.your_password'), type: 'password', autocomplete: 'current-password',
      testid: 'admin-password', validate: (v) => (v ? '' : t('users.password_required')),
    }],
    onSubmit: async (v, f) => {
      try {
        await run(v);
        return true;
      } catch (e) {
        if (!(e instanceof ApiError)) throw e;
        if (e.code === 'wrong_admin_password') { f.setError('admin_password', errText(e)); return false; }
        if (e.code === 'conflict' && conflict) { conflict(f); return false; }
        throw e;
      }
    },
  });
}

const LOGIN_RE = /^[a-z_][a-z0-9_-]{0,31}$/;
const pwCheck = (v) => (v.length >= 8 ? '' : t('users.short_password'));

async function addUser() {
  const r = await adminForm({
    title: t('node.user_add'),
    fields: [
      { name: 'username', label: t('users.login'), hint: t('users.login_hint'), testid: 'new-user', required: true, validate: (v) => (LOGIN_RE.test(v) ? '' : t('users.bad_login')) },
      { name: 'full_name', label: t('users.full_name'), attrs: { maxlength: 64 } },
      { name: 'password', label: t('users.password'), type: 'password', autocomplete: 'new-password', hint: t('users.password_hint'), testid: 'new-pass', validate: pwCheck },
      { name: 'admin', label: t('node.user_make_admin'), type: 'checkbox', value: false },
    ],
    submit: { label: t('node.user_create'), kind: 'primary', testid: 'confirm' },
    run: (v) => post('/api/v1/users', {
      username: v.username, full_name: v.full_name || undefined, password: v.password, admin: v.admin, admin_password: v.admin_password,
    }, { label: t('node.task_user_create', { name: v.username }) }),
    conflict: (f) => f.setError('username', t('node.user_exists')),
  });
  if (!r) return;
  toast(t('users.created', { name: r.username }), 'ok');
  await store.refresh(['users']);
}

async function setPassword(u) {
  const r = await adminForm({
    title: t('node.user_password_for', { name: u.name }),
    fields: [{ name: 'password', label: t('users.new_password'), type: 'password', autocomplete: 'new-password', hint: t('users.password_hint'), testid: 'new-pass', validate: pwCheck }],
    submit: { label: t('node.user_password'), kind: 'primary', testid: 'confirm' },
    run: (v) => put(`/api/v1/users/${encodeURIComponent(u.name)}/password`, { password: v.password, admin_password: v.admin_password },
      { label: t('node.task_user_password', { name: u.name }) }),
  });
  if (r) toast(t('common.saved'), 'ok');
}

async function toggleAdmin(u) {
  const grant = !u.admin;
  const r = await adminForm({
    title: grant ? t('users.grant') : t('users.revoke'),
    intro: grant ? t('users.grant_text', { name: u.name }) : t('users.revoke_text', { name: u.name }),
    submit: { label: grant ? t('users.grant') : t('users.revoke'), kind: grant ? 'primary' : 'danger', testid: 'confirm' },
    run: (v) => put(`/api/v1/users/${encodeURIComponent(u.name)}/admin`, { admin: grant, admin_password: v.admin_password },
      { label: grant ? t('node.task_user_grant', { name: u.name }) : t('node.task_user_revoke', { name: u.name }) }),
    conflict: (f) => f.formError(t('node.user_last_admin')),
  });
  if (!r) return;
  toast(t('common.saved'), 'ok');
  await store.refresh(['users']);
}

async function removeUser(u) {
  const named = t('node.user_delete_named', { name: u.name });
  const ok = await confirmDialog({
    title: named, text: t('users.delete_text', { name: u.name }), ok: named, danger: true,
    typeToConfirm: u.name, testid: 'confirm-user-delete',
  });
  if (!ok) return;
  const r = await adminForm({
    title: named,
    submit: { label: named, kind: 'danger', testid: 'confirm' },
    run: (v) => del(`/api/v1/users/${encodeURIComponent(u.name)}`, { admin_password: v.admin_password }, { label: named }),
    conflict: (f) => f.formError(t('node.user_last_admin')),
  });
  if (!r) return;
  toast(t('node.user_deleted', { name: u.name }), 'ok');
  await store.refresh(['users']);
}

function userItems(ctx, u) {
  const self = u.name === ctx.session.user;
  const selfHint = t('node.self_forbidden');
  return [
    { label: t('node.user_password'), testid: 'user-password', onSelect: () => setPassword(u) },
    {
      label: u.admin ? t('users.revoke') : t('users.grant'), testid: 'user-admin',
      disabled: self && u.admin, title: self && u.admin ? selfHint : undefined, onSelect: () => toggleAdmin(u),
    },
    { separator: true },
    { label: t('node.user_delete'), danger: true, testid: 'user-delete', disabled: self, title: self ? selfHint : undefined, onSelect: () => removeUser(u) },
  ];
}

async function usersTab(content, ctx) {
  const me = ctx.session.user;
  const add = button({ label: t('node.user_add'), icon: 'plus', kind: 'primary', small: true, testid: 'user-add', onClick: () => addUser() });
  const tbl = table({
    testid: 'users', label: t('tab.users'),
    columns: [
      { key: 'name', label: t('users.login'), render: (u) => (u.name === me ? h('span', u.name, ' ', h('span.muted', t('node.you'))) : u.name) },
      { key: 'full_name', label: t('users.full_name'), render: (u) => u.full_name || '—' },
      { key: 'role', label: t('node.role'), render: (u) => (u.admin ? t('node.role_admin') : u.nas ? t('node.role_user') : t('users.no_nas')) },
      { key: 'samba', label: t('users.samba'), status: true, stLabel: true, render: (u) => status(u.samba ? 'ok' : 'off', u.samba ? t('node.yes') : t('node.no')) },
    ],
    rows: [], key: (u) => u.name,
    actions: (u) => userItems(ctx, u),
    actionsLabel: (u) => t('node.user_actions', { name: u.name }),
    empty: t('node.users_empty'),
  });
  const el = panel({ title: t('tab.users'), tools: add, testid: 'users-panel' }, tbl);
  const setError = slotBefore(el, tbl);
  content.append(el, caption(t('users.footer')));
  ctx.watch(['users'], (s) => {
    const st = s.get('users');
    setError(st.error && !st.data ? errorBox(st.error, () => store.refresh(['users'])) : null);
    const list = [...((st.data && st.data.users) || [])].sort((a, b) => (b.name === me) - (a.name === me) || a.name.localeCompare(b.name));
    tbl.update(list);
  });
}

// --- Access (§4.9) ----------------------------------------------------------------------------

const fwName = (o) => ({ media: t('fw.media'), smb: t('fw.smb'), discovery: t('fw.discovery'), cockpit: t('fw.cockpit') }[o.name] || o.name);
const fwPorts = (o) => [...(o.services || []), ...(o.ports || [])].join(', ');

async function accessTab(content, ctx) {
  content.append(firewallPanel(ctx));
  if (ctx.features.ssh) content.append(sshPanel(ctx));
  content.append(cockpitPanel(ctx));
}

function firewallPanel(ctx) {
  const notes = h('div', { hidden: true });
  // Spec §5: every switch sits in a settings row (title, ports under it, switch
  // centred on the right), the same layout as the SSH row below, at every size.
  const list = h('div.fw-openings', { 'data-testid': 'fw-openings', role: 'group', 'aria-label': t('node.fw_title') });
  const rows = new Map();
  let names = '';
  const setOpening = (o) => async (on) => {
    await put(`/api/v1/firewall/openings/${encodeURIComponent(o.name)}`, { open: on },
      { label: on ? t('node.task_fw_open', { name: fwName(o) }) : t('node.task_fw_close', { name: fwName(o) }) });
    await store.refresh(['firewall']);
  };
  const syncOpenings = (openings) => {
    const key = JSON.stringify(openings.map((o) => [o.name, fwPorts(o)]));
    if (key !== names) {
      // The set of openings changed: rebuild (focus goes back to the same switch).
      names = key;
      rows.clear();
      keepFocus(list, () => list.replaceChildren(...(openings.length ? openings.map((o) => {
        const row = settingRow({
          title: fwName(o), description: fwPorts(o) || '—', descClass: 'mono', checked: o.open, testid: `fw-${o.name}`,
          titleId: `fw-name-${o.name}`, descId: `fw-ports-${o.name}`, onChange: setOpening(o),
        });
        rows.set(o.name, row.querySelector('input'));
        return row;
      }) : [empty(t('node.fw_none'))])));
      return;
    }
    // Same openings: only the switches' state, never while one is being changed.
    for (const o of openings) {
      const input = rows.get(o.name);
      if (input && input.getAttribute('aria-busy') !== 'true') input.checked = Boolean(o.open);
    }
  };
  const zones = table({
    testid: 'fw-zones', label: t('fw.zones'),
    columns: [
      { key: 'name', label: t('node.fw_zone'), render: (z) => z.name },
      { key: 'interfaces', label: t('node.fw_ifaces'), mono: true, render: (z) => (z.interfaces || []).join(', ') || '—' },
      { key: 'services', label: t('node.fw_services'), mono: true, render: (z) => (z.services || []).join(', ') || '—' },
      { key: 'ports', label: t('node.fw_ports'), mono: true, render: (z) => (z.ports || []).join(', ') || '—' },
    ],
    rows: [], key: (z) => z.name, empty: t('common.none'),
  });
  // The zones table sits in a wrapper: the panel keeps its padded body (the openings are settings rows).
  const details = h('details', { 'data-testid': 'fw-zones-box' }, h('summary', t('fw.zones')), h('div.fw-zones', { tabindex: 0, role: 'region', 'aria-label': t('fw.zones') }, zones));
  const el = panel({ title: t('node.fw_title'), testid: 'fw' }, caption(t('fw.subtitle')), notes, list, details);
  ctx.watch(['firewall'], (s) => {
    const st = s.get('firewall');
    const fw = st.data;
    const note = !fw ? (st.error ? errorBox(st.error, () => store.refresh(['firewall'])) : null)
      : !fw.running ? alert('warn', t('fw.not_running')) : null;
    notes.replaceChildren(...(note ? [note] : []));
    notes.hidden = !note;
    if (fw) syncOpenings((fw.openings || []).filter((o) => o.name !== 'ssh'));
    const def = fw && fw.default_zone;
    zones.update(((fw && fw.zones) || []).map((z) => ({ ...z, name: z.name === def ? `${z.name} (${t('node.fw_default')})` : z.name })));
  });
  return el;
}

function sshState(d) {
  if (!d.enabled) return status('off', t('node.ssh_off'));
  if (!d.active) return status('warn', t('node.ssh_stopped'));
  return d.port_open ? status('ok', t('node.ssh_on_open')) : status('warn', t('node.ssh_on_closed'));
}

function sshPanel(ctx) {
  const state = h('span', { 'data-testid': 'ssh-state' });
  const body = h('div.stack.tight');
  const el = panel({ title: t('ssh.title'), tools: state, testid: 'ssh-panel' }, body);
  let input = null;
  let desc = null;
  const setSsh = async (on) => {
    if (on && !(await confirmDialog({ title: t('node.ssh_on_q'), text: t('ssh.confirm'), ok: t('node.ssh_turn_on') }))) {
      throw new ApiError(0, 'aborted', 'aborted'); // flips the switch back without an error toast
    }
    await put('/api/v1/ssh', { enabled: on }, { label: on ? t('node.task_ssh_on') : t('node.task_ssh_off') });
    await store.refresh(['ssh', 'firewall']);
  };
  ctx.watch(['ssh'], (s) => {
    const st = s.get('ssh');
    if (!st.data) {
      body.replaceChildren(st.error ? errorBox(st.error, () => store.refresh(['ssh'])) : skeleton({ rows: 1, title: false }));
      state.replaceChildren();
      input = null;
      return;
    }
    const d = st.data;
    const hint = t('ssh.hint', { n: num(d.authorized_keys ?? 0) });
    state.replaceChildren(sshState(d));
    if (!input) {
      const row = settingRow({ title: t('node.ssh_allow'), description: hint, checked: d.enabled, testid: 'ssh', onChange: setSsh });
      input = row.querySelector('input');
      desc = row.querySelector('.setting-desc');
      body.replaceChildren(row);
      return;
    }
    if (input.getAttribute('aria-busy') !== 'true') input.checked = Boolean(d.enabled);
    if (desc) desc.textContent = hint;
  });
  return el;
}

function cockpitPanel(ctx) {
  const unitKey = store.define('svc:cockpit.socket', { path: '/api/v1/services/cockpit.socket' });
  const state = h('span', { 'data-testid': 'cockpit-state' });
  const body = h('div.stack.tight');
  const el = panel({ title: t('fw.cockpit'), tools: state, testid: 'cockpit' }, body);
  let key = '';
  ctx.watch(['firewall', unitKey], (s) => {
    const fw = s.data('firewall');
    const opening = fw && (fw.openings || []).find((o) => o.name === 'cockpit');
    const open = Boolean(opening && opening.open);
    const unit = s.data(unitKey);
    const act = unit && unit.active_state;
    state.replaceChildren(!unit ? '' : act === 'active' ? status('ok', t('adv.stopped'))
      : act === 'failed' ? status('bad', t('node.cockpit_failed')) : status('off', t('node.cockpit_off')));
    const k = `${open}|${fw ? 1 : 0}`;
    if (k === key) return;
    key = k;
    keepFocus(body, () => body.replaceChildren(
      h('p', t('node.cockpit_text')),
      caption(t('adv.cockpit_text')),
      open
        ? h('div.row', linkButton({ label: t('adv.open'), href: cockpitUrl(), external: true, testid: 'cockpit-open' }))
        : h('div.stack.tight',
          h('div.row', button({ label: t('adv.open'), icon: 'external', disabled: true, testid: 'cockpit-open' })),
          caption(t('adv.needs_port'))),
    ));
  });
  return el;
}
