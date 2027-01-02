// SPDX-License-Identifier: MPL-2.0
// Everything a page is built from, in one import. The modules behind it:
//   dom.js       h, draw, ids, phone                     i18n.js    t, numbers, sizes, dates
//   controls.js  buttons, switches, fields, say, lamp    menu.js    menus and small panels
//   dialog.js    windows, confirmations, forms           toast.js   messages
//   table.js     the table                               pieces.js  sections, rows, notes, meter
//   kit.js       page, listPage, live, states            case.js    disks and boxes in the server
//   icons.js     glyphs, signs, marks                    art.js     drawings of objects
//   words.js     words for codes of the API              notices.js words for what is wrong
//   objects.js   refs: find, nameOf, hrefOf              actions.js what can be done with an object

export * from './art.js';
export * from './case.js';
export * from './chart.js';
export * from './controls.js';
export * from './dialog.js';
export * from './dom.js';
export { bytes, buildDate, currentLang, date, dateTime, duration, has, nextVersion, num, osFullName, osName, osVersion, percent, rate, relTime, t, time, tn, when } from './i18n.js';
export { icon, mark, obj, said } from './icons.js';
export * from './kit.js';
export * from './menu.js';
export * from './pieces.js';
export * from './table.js';
export * from './tasks.js';
export * from './toast.js';
export * from './words.js';
/** The name say() had before. */
export { say as status } from './controls.js';
