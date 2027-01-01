// SPDX-License-Identifier: MPL-2.0
// One's own app: #build (empty), #build/<app of the catalogue> (its file, ready to change). Form and Compose are one text.
import { obj, btn, icon, art, esc, tb } from '../kit.js';
import { say } from '../mockup.js';
import { app, door } from './catalog.js';
import { crumb } from '../data.js';
import { editor, wire, put, volume, reset } from './_compose.js';
import { cancel } from './_forms.js';

const EMPTY = `services:
  freshrss:
    image: docker.io/freshrss/freshrss:1
    restart: unless-stopped
    ports:
      - "8080:80"   # слева порт сервера
    volumes:
      - data:/var/www/FreshRSS/data
      - /srv/pools/media/Семья/Ленты:/import:ro
    environment:
      CRON_MIN: "3,33"
    # проверка, что страница отвечает
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost/"]
      interval: 60s
`;
const BAD = `services:
  player:
    image: docker.io/example/player:2
    privileged: true
    ports:
      - "8123:80"
    volumes:
      - /home/anna/Music:/music
`;
const IMMICH = `services:
  server:
    image: ghcr.io/immich-app/immich-server:v4
    restart: unless-stopped
    mem_limit: 4g
    ports:
      - "2283:2283"
    volumes:
      - photos:/data
      - /srv/pools/media/Фото:/mnt/photos:ro
    environment:
      DB_HOSTNAME: database
      REDIS_HOSTNAME: cache
    depends_on:
      - database
      - cache
  learning:
    image: ghcr.io/immich-app/immich-machine-learning:v4
    volumes:
      - models:/cache
  cache:
    image: docker.io/valkey/valkey:9
  database:
    image: ghcr.io/immich-app/postgres:19-vectorchord1.5.0
    environment:
      POSTGRES_DB: immich
    volumes:
      - database:/var/lib/postgresql
    shm_size: 128mb
`;
/** The file of an app of the catalogue, with the port it really has. */
export function fileOf(h, id, port) {
  if (id === 'immich') return IMMICH; const x = app(id); if (!x) return EMPTY;
  return `services:\n  ${x.id}:\n    image: docker.io/library/${x.id}:latest\n    restart: unless-stopped\n    mem_limit: ${x.mem < 1 ? `${x.mem * 1024}m` : `${x.mem}g`}\n    ports:\n      - "${port || door(h, x.port).port}:80"\n    volumes:\n      - data:/data\n${x.folder?.[1] ? `      - /srv/pools/media/${x.folder[1]}:/files${x.folder[2] ? '' : ':ro'}\n` : ''}    environment:\n      TZ: Europe/Kyiv\n`;
}
const DIRS = { media: ['Фильмы', 'Фото', 'Семья', 'Семья/Ленты', 'Семья/Книги'], archive: ['Копии'] };

export default {
  css: true,
  title: (c) => (app(c.object) ? `${app(c.object).name}, вручную` : 'Своё приложение'),
  crumbs: (c) => [crumb(c.home.servers[0]), ['Контейнеры', '#containers']],
  node: () => 'containers',
  body(ctx) {
    const x = app(ctx.object), text = x ? fileOf(ctx.home, x.id) : ctx.object === 'bad' ? BAD : EMPTY;
    return `<section class="hero"><div class="words"><h1 class="t2">${x ? `${x.name}, настройка вручную` : 'Своё приложение'}</h1><p>Заполните форму или вставьте файл Compose. Это одно и то же: правка с одной стороны сразу видна с другой.</p></div><div class="go">${btn('Запустить', 'run:', { c: 'main', more: 'data-run' })}${btn('Вставить файл', 'dialog:build/paste', { c: 'quiet' })}</div></section>${editor(ctx, text)}`;
  },
  ready(main) { wire(main, (n) => { const b = main.querySelector('[data-run]'); b.setAttribute('aria-disabled', String(!!n)); b.querySelector('span').textContent = n ? 'Сначала исправьте' : 'Запустить'; }); },
  on: {
    run(_, b, { home: h, draw }) { const c = { kind: 'container', id: 'freshrss', name: 'FreshRSS', what: 'Своё приложение', glyph: 'rss', s: 'busy', word: 'Скачивается, 18 %', port: 8082, mem: 0, cpu: 0, data: 'Своя папка' }; h.servers[0].containers.unshift(c); reset(); location.hash = '#container/freshrss'; setTimeout(() => { Object.assign(c, { fresh: 1, s: 'ok', word: 'Работает', mem: .1, cpu: 1 }); draw(); say('FreshRSS запущен'); }, 7000); },
  },
  dialogs: {
    paste: () => ({ title: 'Вставить файл Compose', size: 'wide', body: `<p class="mut">Вставьте текст целиком или перетащите сюда файл compose.yaml. Перед запуском всё можно поправить.</p><div class="paper plain"><textarea rows="12" spellcheck="false" wrap="off" aria-label="Текст файла" placeholder="services:" autofocus></textarea></div>`, bar: cancel() + btn('Открыть', 'none:', { c: 'main', more: 'data-open' }),
      ready(w, ctx) { const t = w.querySelector('textarea'); w.addEventListener('drop', async (e) => { const f = e.dataTransfer?.files[0]; if (!f) return; e.preventDefault(); t.value = await f.text(); }, { once: true }); w.querySelector('[data-open]').onclick = () => { if (!t.value.trim()) { t.focus(); return; } const d = document.querySelector('.code2 textarea'); d.value = t.value; d.dispatchEvent(new Event('input', { bubbles: true })); w.close(); say('Файл открыт'); }; } }),
    browse({ arg, home: h }) {
      const now = volume(+arg[0]);
      const row = (p, d, free) => `<li><label class="d${d.split('/').length}"><input type="radio" name="dir" value="/srv/pools/${p}/${d}" ${now?.from === `/srv/pools/${p}/${d}` ? 'checked' : ''}>${obj('folder', 'ok', 'x24')}<span><b>${d.split('/').at(-1)}</b></span></label></li>`;
      return { title: 'Какую папку показать?', body: `<div class="browse"><ul class="picks"><li><label><input type="radio" name="dir" value="data" ${now && now.from[0] !== '/' ? 'checked' : ''}>${art.box ? obj('container', 'ok', 'x24') : ''}<span><b>Своя папка приложения</b><small>Её больше никто не видит. Подходит для настроек и базы</small></span></label></li></ul>${h.servers[0].pools.map((p) => `<h3>${obj('pool', p.s === 'bad' ? 'bad' : 'ok')}${p.name}<small>свободно ${tb(p.size - p.used)}</small></h3><ul class="picks">${(DIRS[p.id] || []).map((d) => row(p.id, d)).join('')}</ul>`).join('')}</div>`, bar: cancel() + btn('Выбрать', 'none:', { c: 'main', more: 'data-open' }),
        ready(w) { w.querySelector('[data-open]').onclick = () => { const v = w.querySelector(':checked'); if (v) put(+arg[0], { from: v.value }); w.close(); }; } };
    },
  },
};
