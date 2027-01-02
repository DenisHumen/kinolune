// SPDX-License-Identifier: MPL-2.0
// The step-by-step guides (DOC-011, docs/user/*/*-step-*.md) repeat commands
// and words that belong to others: the installer, the page of the server, the
// app, the installer of Kinolune OS. A person looks for exactly those words on
// the screen, so a change there has to reach the guides:
//   - the three languages have the same steps, pictures and commands, and every
//     step says what appears and what to do when it did not work;
//   - every command is one of ours, written where it belongs;
//   - quoted words of the app, the page and the installers exist there;
//   - when the app has its tour «Films on another computer?» (UI-058), its
//     titles and its commands are those of the guides.
import assert from 'node:assert/strict';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

const repo = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const read = (path) => readFileSync(join(repo, path), 'utf8').replace(/\r\n/g, '\n');
const langs = ['en', 'ru', 'uk'];
// KINOLUNE_L10N: the texts of another checkout of the app.
const l10n = process.env.KINOLUNE_L10N ?? join(repo, 'clients/flutter/app/lib/l10n');
const arb = Object.fromEntries(langs.map((l) => [l, JSON.parse(readFileSync(join(l10n, `app_${l}.arb`), 'utf8'))]));
const web = Object.fromEntries(langs.map((l) => [l, JSON.parse(read(`server/web/i18n/${l}.json`))]));
// The web control of Kinolune OS.
const os = Object.fromEntries(langs.map((l) => [l, JSON.parse(read(`distro/i18n/${l}.json`))]));
const installer = read('packaging/server/install-server.sh');
const osInstaller = read('distro/installer/internal/tui/i18n.go');

const names = readdirSync(join(repo, 'docs/user/en')).filter((f) => /^\d+-step-/.test(f));
const guide = (lang, name) => read(`docs/user/${lang}/${name}`);
const named = (lang, slug) => guide(lang, names.find((n) => n.includes(slug)));

const marks = {
  en: ['**What appears:**', "**If it didn't work.**"],
  ru: ['**Появится:**', '**Если не получилось.**'],
  uk: ['**З’явиться:**', '**Якщо не вийшло.**'],
};
/** The numbered steps of a guide: [title, body]. */
const steps = (md) =>
  md
    .split(/^(?=#{2,3} )/m)
    .filter((part) => /^#{2,3} \d+\. /.test(part))
    .map((part) => [/^#+ \d+\. (.+)$/m.exec(part)[1], part]);
const commands = (md) => [...md.matchAll(/^ *```bash\n([\s\S]*?)\n *```$/gm)].map((m) => m[1].trim());
const pictures = (md, lang) =>
  [...md.matchAll(/!\[([^\]]*)\]\(([^)]+)\)/g)].map(([, alt, path]) => {
    assert.ok(alt.trim(), `a picture without words: ${path}`);
    assert.ok(path.includes(`/steps/${lang}/`), `a picture of another language: ${path}`);
    assert.ok(existsSync(join(repo, 'docs/user', lang, path)), `no picture ${path}`);
    return path.replace(`/steps/${lang}/`, '/');
  });

test('there is a guide for every way, in every language', () => {
  for (const lang of langs) {
    assert.deepEqual(readdirSync(join(repo, 'docs/user', lang)), readdirSync(join(repo, 'docs/user/en')), lang);
  }
  for (const way of ['windows', 'mac', 'linux', 'nas-router', 'kinolune-os', 'docker', 'service', 'media-servers', 'not-found']) {
    assert.ok(names.some((n) => n.includes(way)), way);
  }
});

test('the languages have the same steps, pictures and commands', () => {
  for (const name of names) {
    const en = guide('en', name);
    for (const lang of langs) {
      const md = guide(lang, name);
      const where = `${lang}/${name}`;
      assert.equal(steps(md).length, steps(en).length, `${where}: steps`);
      assert.deepEqual(commands(md), commands(en), `${where}: commands`);
      assert.deepEqual(pictures(md, lang), pictures(en, 'en'), `${where}: pictures`);
      for (const [title, body] of steps(md)) {
        for (const mark of marks[lang]) assert.equal(body.split(mark).length, 2, `${where}, «${title}»: ${mark}`);
      }
    }
  }
});

test('the commands are those of the installer and of the chapters', () => {
  const ways = { docker: 'curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker', service: 'curl -fsSL https://kinolune.com/install.sh | sh -s -- --service' };
  for (const [slug, command] of Object.entries(ways)) {
    assert.ok(installer.includes(`#   ${command}\n`), `install-server.sh: ${command}`);
    for (const lang of langs) {
      assert.ok(guide(lang, '13-server.md').includes(`\n${command}\n`), `${lang}/13-server.md: ${command}`);
      assert.deepEqual(commands(named(lang, `server-${slug}`)), [command, `${command} --uninstall`], `${lang}: ${slug}`);
      assert.ok(read(`docs/screenshots/steps/${lang}/${slug}-paste.svg`).includes(`$ ${command}<`), `${lang}: picture of ${slug}`);
    }
  }
  // One name and password for everything in Kinolune OS: no setup code, no command.
  assert.deepEqual(commands(named('en', 'kinolune-os')), []);
  // The line about a firewall, with the port of the server.
  const port = /^PORT=(\d+)$/m.exec(installer)[1];
  const [allow] = commands(named('en', 'not-found'));
  assert.ok(installer.includes(allow.replace(port, '$port')), allow);
});

test('the pictures of the terminal show what the installer prints', () => {
  for (const lang of langs) {
    for (const name of ['docker-ask', 'docker-done', 'service-ask', 'service-done']) {
      const svg = read(`docs/screenshots/steps/${lang}/${name}.svg`);
      const lines = [...svg.matchAll(/xml:space="preserve">([^<]*)</g)].map((m) => m[1]).filter((s) => s.trim());
      assert.ok(lines.length > 2, name);
      for (const line of lines) {
        const source = line
          .replace('kinolune-server,', '$NAME,')
          .replace(/0\.1\.0-alpha\.\d+/, '$new_version')
          .replace('localhost:8487', '$here:$port')
          .replace('192.168.0.10:8487', '$addr:$port')
          .replace('ABCD-EFGH-JKLM-NPQR', '${2:-$3}')
          .replace(' [Y/n]', '')
          .trim();
        assert.ok(installer.includes(source), `${lang}/${name}: the installer does not say «${source}»`);
      }
    }
    for (const name of ['os-disk', 'os-admin', 'os-confirm', 'os-done']) {
      const svg = read(`docs/screenshots/steps/${lang}/${name}.svg`).replaceAll('&#x27;', "'");
      for (const [, line] of svg.matchAll(/xml:space="preserve">([^<]*)</g)) {
        const words = line.replace(/&gt;|\[.*\]/g, '').replace('sda:', '%s:').trim();
        if (!words || words.startsWith('SSD')) continue;
        assert.ok(osInstaller.includes(`"${words}`) || osInstaller.includes(words), `${lang}/${name}: «${words}»`);
      }
    }
  }
});

// Words that a guide quotes: keys of the page of the server, of the app and of the web control.
const quotes = {
  'server-docker': { web: ['secure.go', 'account.title', 'folders.title', 'folders.chosen', 'folders.next'], app: ['serverSetupFoundAction'] },
  'server-service': { web: ['secure.go', 'account.title', 'folders.title', 'folders.chosen', 'folders.next'], app: ['serverSetupFoundAction'] },
  'kinolune-os': {
    web: [], app: [],
    os: ['login.submit', 'setup.start', 'setup.films_title', 'setup.films_pick', 'setup.films_done', 'folder.create', 'setup.skip', 'setup.folder_done', 'setup.phone_title'],
  },
  'windows-folder': { web: [], app: ['navSettings', 'settingsGroupLibrary', 'addSourceTitle', 'sourcesAddDiscovered', 'sourcesSmbSetupConnect', 'sourcesSmbSetupUseFolder', 'sourcesSmbSetupUp'] },
  'mac-folder': { web: [], app: ['addSourceTitle', 'sourcesAddDiscovered', 'sourcesSmbSetupConnect', 'sourcesSmbSetupUseFolder'] },
  'linux-folder': { web: [], app: ['addSourceTitle', 'sourcesPlaceNetwork', 'sourcesTypeSmb', 'sourcesSmbSetupServerField', 'sourcesSmbSetupNext', 'sourcesSmbSetupUseFolder'] },
  'nas-router': { web: [], app: ['addSourceTitle', 'sourcesAddDiscovered', 'sourcesPlaceNetwork', 'sourcesTypeFtp', 'sourcesSmbSetupUseFolder'] },
  'media-servers': { web: [], app: ['addSourceTitle', 'sourcesAddDiscovered', 'sourcesPlaceServer', 'sourcesJellyfinSignIn', 'sourcesJellyfinModeQuickConnect', 'sourcesPlexNewCode'] },
  'not-found': { web: [], app: ['addSourceTitle', 'sourcesPlaceNetwork', 'sourcesPlaceServer', 'sourcesTypeSmb', 'settingsDiagnosticsExport'] },
};

test('the quoted words are on the screens', () => {
  assert.deepEqual(names.map((n) => n.replace(/^\d+-step-|\.md$/g, '')).sort(), Object.keys(quotes).sort());
  for (const [slug, { web: page, app, os: control = [] }] of Object.entries(quotes)) {
    for (const lang of langs) {
      const md = named(lang, slug);
      for (const key of page) assert.ok(web[lang][key] && md.includes(web[lang][key]), `${lang}/${slug}: «${web[lang][key]}» (${key} of the page)`);
      for (const key of control) assert.ok(os[lang][key] && md.includes(os[lang][key]), `${lang}/${slug}: «${os[lang][key]}» (${key} of the web control)`);
      for (const key of app) assert.ok(arb[lang][key] && md.includes(arb[lang][key]), `${lang}/${slug}: «${arb[lang][key]}» (${key} of the app)`);
    }
  }
});

// The tour of the app goes the same way; it may put two steps into one.
const tour = {
  'windows-folder': ['tourWindows1Title', 'tourWindows1Text', 'tourWindows1Help', 'tourWindows2Help', 'tourAwakeTitle', 'tourAwakeText'],
  'mac-folder': ['tourMac1Title', 'tourMac1Text', 'tourMac1Help', 'tourMac2Help', 'tourAwakeTitle'],
  'nas-router': ['tourNas1Title', 'tourNas2Title', 'tourNas2Text'],
  'server-docker': ['tourLinux1Title', 'tourLinux1Help', 'tourLinux2Title', 'tourLinux2Text', 'tourLinux3Title', 'tourLinux3Help', 'tourLinux4Title'],
  'server-service': ['tourLinux2Title', 'tourLinux3Title', 'tourLinux4Title'],
  'kinolune-os': ['tourOs1Title', 'tourOs1Text', 'tourOs2Title', 'tourOs3Title', 'tourOs3Help', 'tourOs4Help'],
  'media-servers': ['tourServer1Title', 'tourServer1Text', 'tourServer2Title', 'tourServer2Help'],
};
// A guide writes paths and commands with its own quotes, one more word in
// between is allowed: the sentences of the tour have to be there.
const plain = (s) => s.replace(/[“”"«»`*]/g, '').replace(/[’']/g, "'").replace(/\s+/g, ' ').toLowerCase();
const sentences = (s) => plain(s).split(/(?<=[.?!:])\s+/).map((x) => x.replace(/[.,:;]$/, ''));

test('the tour of the app says the same', { skip: !arb.en.tourWindows1Title && 'the app has no tour yet (UI-058)' }, () => {
  const missing = [];
  for (const [slug, keys] of Object.entries(tour)) {
    for (const lang of langs) {
      const md = plain(named(lang, slug));
      for (const key of keys) {
        for (const s of sentences(arb[lang][key])) if (!md.includes(s)) missing.push(`${lang}/${slug}: ${key}: ${s}`);
      }
    }
  }
  assert.deepEqual(missing, []);
});
