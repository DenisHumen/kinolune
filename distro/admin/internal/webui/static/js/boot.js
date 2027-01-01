// SPDX-License-Identifier: MPL-2.0
// Not a module: it runs also when a part of the page did not arrive (BUG-777). The browser then
// starts nothing and the screen stays black. Here the page is loaded again, twice at most;
// after that it says so and offers a button.

(() => {
  const KEY = 'kinolune-boot';
  const TRIES = 2;
  const WAIT = 20000;
  const TEXT = {
    ru: ['Страница загрузилась не полностью', 'Проверьте, что сервер включён и сеть работает.', 'Загрузить снова'],
    en: ['The page did not load completely', 'Check that the server is on and the network works.', 'Load again'],
    uk: ['Сторінка завантажилася не повністю', 'Перевірте, що сервер увімкнено і мережа працює.', 'Завантажити ще раз'],
  };
  const app = () => document.getElementById('app');
  const started = () => [...(app()?.children || [])].some((x) => x.localName !== 'noscript');
  const read = () => { try { return Number(sessionStorage.getItem(KEY)) || 0; } catch { return TRIES; } };
  const write = (n) => { try { if (n) sessionStorage.setItem(KEY, n); else sessionStorage.removeItem(KEY); } catch { /* private window: no second try */ } };
  let over = false;

  function say() {
    if (over || started()) return;
    over = true;
    write(0);
    const [title, text, again] = TEXT[(navigator.language || '').slice(0, 2)] || TEXT.en;
    const box = document.createElement('div');
    box.className = 'noscript';
    box.setAttribute('role', 'alert');
    box.dataset.testid = 'boot-failed';
    const add = (tag, words) => { const x = document.createElement(tag); x.textContent = words; box.append(x); return x; };
    add('h1', title);
    add('p', text);
    const button = add('button', again);
    button.className = 'btn primary';
    button.onclick = () => location.reload();
    app().append(box);
  }

  function failed() {
    if (over || started()) return;
    const n = read();
    if (n >= TRIES) { say(); return; }
    over = true;
    write(n + 1);
    setTimeout(() => location.reload(), 500 * (n + 1));
  }

  // A module that did not arrive, whichever, is told at the script that wanted it.
  addEventListener('error', (e) => { if (e.target?.localName === 'script') failed(); }, true);
  addEventListener('unhandledrejection', failed);
  addEventListener('load', () => setTimeout(() => { if (started()) write(0); else say(); }, WAIT));
})();
