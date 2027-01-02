// SPDX-License-Identifier: MPL-2.0
.pragma library

// key: [en, ru, uk]; a text with a count has its forms instead (org.kinolune.panel, speech.js).
var words = {
    question: ["Switch to TV mode?", "Перейти в кинорежим?", "Перейти в кінорежим?"],
    close: [
        ["%1 program will close.", "%1 programs will close."],
        ["Закроется %1 программа.", "Закроются %1 программы.", "Закроются %1 программ."],
        ["Закриється %1 програма.", "Закриються %1 програми.", "Закриються %1 програм."]
    ],
    documents: [
        "If there are unsaved documents, the system asks about each one.",
        "Если есть несохранённые документы, система спросит о\u00a0каждом.",
        "Якщо є незбережені документи, система запитає про\u00a0кожен."],
    stay: ["Stay", "Остаться", "Залишитися"],
    go: ["Switch", "Перейти", "Перейти"]
};
