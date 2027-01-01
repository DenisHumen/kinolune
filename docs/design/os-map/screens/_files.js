// SPDX-License-Identifier: MPL-2.0
// Files of the made-up home, folder by folder. Films come from the one list in data.js, so the library, the folder
// and the search name them alike. treeOf(home) is the live tree: uploads add to it, the bin takes from it.
export const dir = (name, size, at, more = {}) => ({ t: 'dir', name, size, at, ...more });
export const file = (name, size, at, more = {}) => ({ t: /\.(mkv|mp4|vob)$/i.test(name) ? 'movie' : /\.(jpg|png|heic)$/i.test(name) ? 'photo' : /\.srt$/.test(name) ? 'subtitles' : 'doc', name, size, at, ...more });
/** A record of data.js as it lies on the disk. */
export const film = ([id, t, y, , name, size, , at]) => {
  const known = { img: `${id}-poster`, known: `${t}, ${y}` };
  return name.endsWith('/') ? dir(name.slice(0, -1), size, at, { ...known, in: [1, 2, 3].map((n) => file(`Caminandes S01E0${n}.mkv`, '213 МБ', at, { img: `caminandes-s1e${n}` })) }) : file(name, size, at, { ...known, view: `${id}-backdrop` });
};
const shots = (from, n) => Array.from({ length: n }, (_, i) => file(`IMG_${from - i}.${i < 2 ? 'heic' : 'jpg'}`, `${(4 - i * .2).toFixed(1).replace('.', ',')} МБ`, i < 2 ? 'Сегодня' : 'Вчера'));
let tree = null;
export function treeOf(h) {
  if (tree) return tree;
  tree = { films: [], photos: [], family: [] }; if (h.set === 'new') return tree;
  const lost = (sub) => h.lost.filter(([, d]) => d === sub).map(([n, , , size, at]) => file(n, size, at, { unknown: 1 }));
  tree.films = [...h.films.map(film), ...lost(''), dir('Диски', '1 ГБ', '12 нояб.', { in: lost('Диски') }), dir('Новое', '1,4 ГБ', '3 нояб.', { in: lost('Новое') })];
  tree.photos = [dir('Телефон Анны', '18 204 фото', 'Сегодня', { in: shots(4823, 5) }), dir('Телефон Максима', '11 930 фото', 'Сегодня', { in: shots(2210, 4) }), dir('Лето 2026', '1 412 фото', '3 сент.', { in: shots(3904, 6) }), dir('Старый альбом', '9 734 фото', '2025', { in: shots(1180, 4) })];
  tree.family = [dir('Документы', '214 файлов', 'Сегодня', { in: [file('Счета за квартиру.xlsx', '86 КБ', 'Вчера'), file('Страховка машины.pdf', '640 КБ', '12 дек.'), file('Паспорт дачи.pdf', '2,3 МБ', '4 нояб.')] }), dir('Дача', '96 файлов', 'Вчера', { in: [file('Смета на крышу.xlsx', '44 КБ', '19 дек.'), file('Крыша.jpg', '3,2 МБ', '18 дек.')] }), dir('Рецепты', '58 файлов', '27 дек.', { in: [file('Рецепт шарлотки.docx', '24 КБ', '27 дек.')] }), file('Список покупок.txt', '2 КБ', 'Сегодня')];
  return tree;
}
