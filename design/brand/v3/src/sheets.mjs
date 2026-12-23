// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v3 (DSN-058): sheets for viewing, not product files. Runs in the page of
// scripts/brand-render-v3.mjs; the wallpapers are painted here, no foreign pictures.

import { squircle } from '../../v2/src/common.mjs';
import { BASE, CANDIDATES, SIZES, FLAT_SIZES } from './poses.mjs';

const inPage = async ({ photo, sq, BASE, CANDIDATES, SIZES, FLAT_SIZES }) => {
  const { canvas, img, glass, encode } = window.kit;
  const v3 = (n) => img(`/brand/v3/${n}`);
  const sizes = [...Object.keys(SIZES).map(Number), ...FLAT_SIZES].sort((a, b) => b - a);
  const icon = {}, free = {}, light = {};
  for (const s of sizes) icon[s] = await v3(`icon/icon-${s}.png`);
  for (const s of Object.keys(SIZES)) free[s] = await v3(`glass/glass-${s}.png`);
  for (const s of [256, 128, 64, 48]) light[s] = await v3(`glass/glass-on-light-${s}.png`);
  const tinted = async (name, colour, s) => {
    const c = canvas(s), x = c.getContext('2d');
    x.drawImage(await v3(name), 0, 0, s, s);
    x.globalCompositeOperation = 'source-in';
    x.fillStyle = colour;
    x.fillRect(0, 0, s, s);
    return c;
  };
  light[32] = await tinted('mark-small.svg', '#0a0a0c', 32); // under 48 px a light ground takes the flat mark
  const sheet = (w, h, bg = '#1a1b1f') => {
    const c = canvas(w, h), x = c.getContext('2d');
    x.fillStyle = bg;
    x.fillRect(0, 0, w, h);
    x.imageSmoothingQuality = 'high';
    const say = (t, X, Y, size = 15, fill = '#b9bac2') => {
      x.fillStyle = fill;
      x.font = `${size}px "Segoe UI", sans-serif`;
      x.fillText(t, X, Y);
    };
    return { c, x, say };
  };
  const out = {};

  { // ---------------------------------------------------------------- overview
    const { c, x, say } = sheet(2000, 2370);
    const old = await img('/brand/v2/glass-crescent/app-icon-light.svg');
    const oldSmall = await img('/brand/v2/glass-crescent/app-icon-small.svg');
    say('Логотип Kinolune v3: стеклянная луна', 40, 56, 30, '#fff');
    const row = 110;
    say('Картинка владельца', 40, row - 12);
    x.fillStyle = '#050506';
    x.fillRect(40, row, 600, 600);
    if (photo) {
      const p = await img('/photo');
      const k = 600 / Math.max(p.width, p.height);
      x.drawImage(p, 40 + (600 - p.width * k) / 2, row + (600 - p.height * k) / 2, p.width * k, p.height * k);
    }
    say('Мастер v3', 680, row - 12);
    x.drawImage(await v3('master/glass-black-2048.webp'), 680, row, 600, 600);
    say('Иконка v3', 1320, row - 12);
    x.drawImage(icon[512], 1320, row, 400, 400);
    say('Нынешняя иконка (v2)', 1320, row + 440);
    x.drawImage(old, 1320, row + 455, 145, 145);
    say('v2 в 48, 32, 16 px', 1490, row + 440);
    [48, 32, 16].reduce((X, s) => (x.drawImage(oldSmall, X, row + 455, s, s), X + s + 16), 1490);

    say('Настоящий размер: 256, 128, 64, 48, 32, 24, 16', 40, 770);
    [256, 128, 64, 48, 32, 24, 16].reduce((X, s) => (x.drawImage(icon[s], X, 790), X + s + 36), 40);
    say('на белом', 940, 770);
    x.fillStyle = '#fff';
    x.fillRect(920, 790, 480, 256);
    [128, 64, 48, 32, 24, 16].reduce((X, s) => (x.drawImage(icon[s], X, 820), X + s + 22), 945);
    say('знак без плитки', 1440, 770);
    [['#000', 1440], ['#fff', 1700]].forEach(([b, X]) => {
      x.fillStyle = b;
      x.fillRect(X, 790, 256, 256);
      const m = b === '#fff' ? light : free;
      x.drawImage(m[128], X + 10, 800);
      x.drawImage(m[64], X + 150, 830);
      x.drawImage(m[48], X + 30, 960);
      x.drawImage(m[32], X + 110, 968);
    });

    say('Увеличено до пикселей: каждый размер нарисован отдельно; внизу для сравнения простое уменьшение большого', 40, 1096);
    x.imageSmoothingEnabled = false;
    const Z = 300, list = [128, 64, 48, 32, 24, 16];
    const plain = (s) => {
      const p = canvas(s), y = p.getContext('2d');
      y.imageSmoothingQuality = 'high';
      y.drawImage(icon[512], 0, 0, s, s);
      return p;
    };
    list.forEach((s, i) => {
      const X = 40 + i * (Z + 24);
      x.drawImage(icon[s], X, 1130, Z, Z);
      x.drawImage(plain(s), X + 75, 1462, 150, 150);
      say(`${s} px`, X, 1122, 13);
    });
    x.imageSmoothingEnabled = true;

    say('Плоский знак одной заливкой', 40, 1670);
    let X = 40;
    for (const [bg, ink] of [['#fff', '#0a0a0c'], ['#0a0a0c', '#fff']]) {
      x.fillStyle = bg;
      x.fillRect(X, 1690, 460, 260);
      x.drawImage(await tinted('mark.svg', ink, 200), X + 20, 1720);
      let Y = 1720;
      for (const s of [64, 48]) {
        x.drawImage(await tinted('mark.svg', ink, s), X + 250, Y);
        Y += s + 24;
      }
      Y = 1720;
      for (const s of [32, 24, 16]) {
        x.drawImage(await tinted('mark-small.svg', ink, s), X + 350, Y);
        Y += s + 24;
      }
      X += 480;
    }
    say('слева mark.svg, справа mark-small.svg', 1010, 1710);
    x.drawImage(await tinted('mark-small.svg', '#fff', 200), 1010, 1730);
    say('tinted', 1300, 1710);
    x.fillStyle = '#0b0b0c';
    x.fillRect(1300, 1730, 200, 200);
    x.drawImage(await v3('layers/glass-tinted-1024.png'), 1300, 1730, 200, 200);

    say('Композиции, из которых выбирали', 40, 2010);
    let i = 0;
    for (const [k, [name, o]] of Object.entries(CANDIDATES)) {
      const g = await glass({ ...BASE, ...o, fit: 1.3 }, 480, 32);
      const px = 40 + i * 240;
      x.fillStyle = '#050506';
      x.fillRect(px, 2030, 230, 230);
      x.drawImage(g, px, 2030, 230, 230);
      say(`${k}. ${name}`, px, 2285);
      i++;
    }
    say('Запасные: C и D (design/brand/v3/runners-up).', 40, 2330);
    out['overview.png'] = await encode(c, 'image/png');
  }

  // Painted wallpapers.
  const W = 640, H = 420;
  const papers = {
    'чёрный': (x) => { x.fillStyle = '#000'; x.fillRect(0, 0, W, H); },
    'белый': (x) => { x.fillStyle = '#fff'; x.fillRect(0, 0, W, H); },
    'серый': (x) => { x.fillStyle = '#7d7f86'; x.fillRect(0, 0, W, H); },
    'рассвет': (x) => {
      const g = x.createLinearGradient(0, 0, W * 0.3, H);
      [[0, '#24365e'], [0.45, '#a9688a'], [0.75, '#f0a36f'], [1, '#ffe1a8']].forEach((s) => g.addColorStop(...s));
      x.fillStyle = g;
      x.fillRect(0, 0, W, H);
    },
    'лес': (x) => {
      x.fillStyle = '#cfdcd6';
      x.fillRect(0, 0, W, H);
      for (let l = 0; l < 4; l++) {
        x.fillStyle = ['#93b0a2', '#5d8270', '#325443', '#142c21'][l];
        for (let i = 0; i < 40; i++) {
          const X = ((i * 97 + l * 41) % 720) - 40, h = 90 + ((i * 53) % 90), Y = 170 + l * 75;
          x.beginPath(); x.moveTo(X, Y + 260); x.lineTo(X + 32, Y - h + 90); x.lineTo(X + 64, Y + 260); x.fill();
        }
      }
    },
    'пёстрый': (x) => {
      const cs = ['#e4572e', '#29335c', '#f3a712', '#a8c686', '#669bbc', '#f7f4ea'];
      for (let i = 0; i < 16; i++) for (let j = 0; j < 11; j++) {
        x.fillStyle = cs[(i * 5 + j * 7 + ((i * j) % 3)) % 6];
        x.fillRect(i * 40, j * 40, 40, 40);
      }
    },
  };
  { // ---------------------------------------------------------------- wallpapers
    const { c, x, say } = sheet(1980, 960);
    let i = 0;
    for (const [name, paint] of Object.entries(papers)) {
      const p = canvas(W, H), y = p.getContext('2d');
      paint(y);
      const m = ['белый', 'рассвет', 'лес'].includes(name) ? light : free;
      y.imageSmoothingQuality = 'high';
      y.drawImage(icon[128], 24, 24);
      y.drawImage(icon[64], 176, 24);
      y.drawImage(icon[48], 176, 104);
      y.drawImage(icon[32], 240, 112);
      y.drawImage(icon[24], 256, 40);
      y.drawImage(icon[16], 292, 44);
      y.drawImage(m[256], 350, 20);
      y.drawImage(m[128], 24, 230);
      y.drawImage(m[64], 176, 250);
      y.drawImage(m[48], 256, 258);
      y.drawImage(m[32], 320, 266);
      y.drawImage(await tinted('mark.svg', '#fff', 96), 390, 300);
      y.drawImage(await tinted('mark.svg', '#0a0a0c', 96), 510, 300);
      const X = 15 + (i % 3) * 655, Y = 40 + Math.floor(i / 3) * 460;
      x.drawImage(p, X, Y);
      say(name, X, Y - 10);
      i++;
    }
    out['wallpapers.png'] = await encode(c, 'image/png');
  }
  { // ---------------------------------------------------------------- shapes
    const { c, x, say } = sheet(1840, 1120, '#4a4d57');
    const back = await v3('layers/background.svg');
    const g = await v3('layers/glass-1024.png');
    const S = 380, half = canvas(512); // halved first: one big step down looks rough
    half.getContext('2d').imageSmoothingQuality = 'high';
    half.getContext('2d').drawImage(g, 0, 0, 512, 512);
    const rr = (r) => (p) => p.roundRect(0, 0, 1024, 1024, r);
    const circle = (p) => p.arc(512, 512, 512, 0, 7);
    // scale: size of the glass layer inside the shape; w,h: canvas in units of 1024
    const list = [
      ['iOS, iPadOS: плитка 1024', (p) => p.addPath(new Path2D(sq)), 1],
      ['Круг: аватар, часы', circle, 0.88],
      ['Скруглённый квадрат, 12 %', rr(123), 1],
      ['macOS: 824 из 1024, тень', null, 1],
      ['Android adaptive: круг 72 из 108', circle, 0.94],
      ['Android: капля', rr([512, 512, 90, 512]), 0.94],
      ['Windows: 8 % и поля', null, 1],
      ['Android TV, tvOS: 5 : 3', null, 1],
    ];
    // size: pixels of the finished tile; small ones take the glass drawn for that size
    const tile = (shape, k, size) => {
      const t = canvas(size), y = t.getContext('2d'), p = new Path2D();
      y.imageSmoothingQuality = 'high';
      y.scale(size / 1024, size / 1024);
      shape(p);
      y.clip(p);
      y.drawImage(back, 0, 0);
      const w = 1024 * k * (size === 64 ? 0.86 : 1), o = (1024 - w) / 2;
      y.drawImage(size === 64 ? free[64] : half, o, o, w, w);
      y.strokeStyle = 'rgba(255,255,255,.14)';
      y.lineWidth = 10;
      y.stroke(p);
      return t;
    };
    list.forEach(([name, shape, k], i) => {
      const X = 40 + (i % 4) * 450, Y = 60 + Math.floor(i / 4) * 520;
      say(name, X, Y - 14, 17, '#fff');
      if (shape) x.drawImage(tile(shape, k, S), X, Y);
      else if (name.startsWith('macOS')) {
        x.save();
        x.shadowColor = 'rgba(0,0,0,.4)'; x.shadowBlur = 14; x.shadowOffsetY = 6;
        x.drawImage(tile((p) => p.addPath(new Path2D(sq)), 1, 306), X + 37, Y + 37);
        x.restore();
      } else if (name.startsWith('Windows')) x.drawImage(tile(rr(82), 1, 340), X + 20, Y + 20);
      else {
        const t = canvas(S, S * 0.6), y = t.getContext('2d'), p = new Path2D();
        y.imageSmoothingQuality = 'high';
        y.scale(S / 1280, S / 1280);
        p.roundRect(0, 0, 1280, 768, 60);
        y.clip(p);
        y.drawImage(back, 0, -256, 1280, 1280);
        y.drawImage(half, 256, 0, 768, 768);
        x.drawImage(t, X, Y + 40);
      }
      if (shape) x.drawImage(tile(shape, k, 64), X, Y + S + 14);
    });
    out['shapes.png'] = await encode(c, 'image/png');
  }
  return out;
};

export const sheets = (tab, { photo }) => tab.evaluate(inPage, { photo, sq: squircle(), BASE, CANDIDATES, SIZES, FLAT_SIZES });
