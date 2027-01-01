// SPDX-License-Identifier: MPL-2.0
// The sign-in: #login and its states wrong, wait, out, code, off.
import { icon, art, btn, mark } from '../kit.js';
import { hands } from './_storage.js';
import { field, points, checkAll } from './_forms.js';
export default {
  css: true,
  title: () => 'Вход', crumbs: () => [], node: () => '',
  body({ home: h, object: o }) {
    const s = h.servers[0], wait = o === 'wait', code = o === 'code', off = o === 'off';
    return `<div class="gate"><div class="srv">${art.server(off ? 'off' : 'ok')}<h1>${s.name}</h1><p>${off ? 'Сервер не отвечает' : h.name}</p></div>
    ${off ? `<div class="in"><p class="mut">Проверьте, что он включён и кабель на месте. Этот компьютер должен быть в той же домашней сети.</p>${btn('Повторить', '#login', { c: 'main', icon: 'refresh' })}<p class="mut">Страница пробует сама каждые 10 секунд.</p></div>`
    : `<form class="in" novalidate>${o === 'out' ? `<p class="note">${icon('lock')}Вы долго не заходили, поэтому вход закрылся</p>` : ''}${wait ? `<p class="note bad" role="alert">${mark('bad')}<span>Слишком много попыток. Следующая через <b>4 минуты 12 секунд</b></span></p>` : ''}
      ${code ? field('Код из приложения на телефоне', '', { hint: 'Шесть цифр, меняются каждые 30 секунд', more: 'inputmode="numeric" maxlength="6" autocomplete="one-time-code" autofocus' }) : `${field('Имя', o ? 'anna' : '', { more: `autocomplete="username" autocapitalize="off" ${o ? '' : 'autofocus'} ${wait ? 'disabled' : ''}` })}${field('Пароль', '', { type: 'password', err: o === 'wrong' ? 'Имя или пароль не подходят. Осталось 3 попытки' : '', more: `autocomplete="current-password" ${o && !wait ? 'autofocus' : ''} ${wait ? 'disabled' : ''}` })}`}
      <button class="btn main" type="submit" ${wait ? 'aria-disabled="true"' : ''}><span>Войти</span></button>${code ? btn('Телефона нет под рукой', 'dialog:login/spare', { c: 'quiet' }) : btn('Забыли пароль?', 'dialog:login/forgot', { c: 'quiet' })}</form>`}</div>`;
  },
  ready(main) { main.classList.add('alone'); main.querySelector('form')?.addEventListener('submit', (e) => { e.preventDefault(); if (e.submitter?.getAttribute('aria-disabled')) return; const [a, b] = main.querySelectorAll('form .inp input'), code = a.maxLength === 6; if (checkAll(code ? [[a, (v) => (/^\d{6}$/.test(v) ? '' : 'Введите шесть цифр из приложения')]] : [[a, (v) => (v ? '' : 'Введите имя')], [b, (v) => (v ? '' : 'Введите пароль')]])) location.hash = '#home'; }); },
  dialogs: {
    forgot: () => ({ title: 'Забыли пароль?', body: `<p>Пароль хранится только на вашем сервере, поэтому письма со сбросом не бывает.</p>${points([['profiles', 'Попросите хозяина дома: он задаст вам новый в разделе «Люди»'], ['television', 'Вы и есть хозяин? Подключите к серверу экран и клавиатуру и выберите «Сменить пароль»']])}`, bar: btn('Понятно', 'close:', { c: 'main' }) }),
    spare: () => ({ title: 'Войти по запасному коду', body: field('Один из 8 запасных кодов', '', { hint: 'Вы распечатали их, когда включали второй шаг. Каждый работает один раз', more: 'autofocus' }), bar: btn('Отмена', 'close:') + btn('Войти', 'b:', { c: 'main' }), ready(w) { const i = w.querySelector('.inp input'); hands(() => { if (checkAll([[i, (v) => (v ? '' : 'Введите код')]])) { w.close(); location.hash = '#home'; } }); } }),
  },
};
