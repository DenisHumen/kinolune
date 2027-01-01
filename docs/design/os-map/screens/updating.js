// SPDX-License-Identifier: MPL-2.0
// The whole screen while the server changes its version: the logo and one line, like at boot. #updating, #updating/back, #updating/long.
import { btn } from '../kit.js';
const LOGO = '../../../distro/admin/internal/webui/static/icon.svg';
export default {
  css: true,
  title: () => 'Обновление', crumbs: () => [], node: () => 'system',
  body: ({ object }) => { const back = object === 'back', long = object === 'long'; return `<div class="up"><img src="${LOGO}" alt="Kinolune OS" width="120" height="120"><div class="pb" role="progressbar" aria-label="Обновление" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${long ? 100 : 62}"><i></i></div><h1>${long ? 'Сервер не отвечает дольше обычного' : back ? 'Возвращаем версию 0.0.9' : 'Устанавливаем 0.1.1'}</h1><p role="status">${long ? 'Подождите ещё 5 минут. Если новая версия не запустится, сервер сам вернёт прежнюю. Не выключайте его из розетки.' : 'Осталось около минуты. Страница откроется сама.'}</p>${long ? btn('Проверить сейчас', 'again:') : ''}</div>`; },
  ready(main) { main.classList.add('alone'); const i = main.querySelector('.pb i'), v = +i.parentElement.getAttribute('aria-valuenow'); i.style.width = `${v}%`; if (v < 100) setTimeout(() => { if (main.contains(i)) location.hash = '#system/updates'; }, 8000); },
};
