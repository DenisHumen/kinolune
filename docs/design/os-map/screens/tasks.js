// SPDX-License-Identifier: MPL-2.0
// "Задачи": the log as a page; on a computer the same rows are in the panel below.
import { taskRows } from '../mockup.js';
import { btn } from '../kit.js';
export default {
  title: () => 'Задачи', node: () => '',
  body: () => `<h1 class="t2">Задачи</h1><div class="tbl log"><table aria-label="Задачи"><thead><tr><th scope="col">Время</th><th scope="col">Предмет и дело</th><th scope="col">Кто начал</th><th scope="col">Ход или итог</th><td></td></tr></thead><tbody>${taskRows()}</tbody></table></div>`,
  dialogs: { details: ({ home, object }) => { const t = home.tasks[+object] || home.tasks[0]; return { title: `${t.name}: ${t.what[0].toLowerCase()}${t.what.slice(1)}`, body: `<p>${t.note}</p><pre class="code">14:01:07  запуск, предел памяти 512 МБ\n14:01:22  память 511 МБ\n14:01:23  остановлен: память кончилась (код 137)</pre>`, bar: btn('Закрыть', 'close:') + (t.name === 'Paperless' ? btn('Дать 1 ГБ и запустить', 'fix:paperless', { c: 'main' }) : '') }; } },
};
