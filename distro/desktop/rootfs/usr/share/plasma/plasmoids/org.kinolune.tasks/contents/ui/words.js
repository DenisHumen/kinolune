// SPDX-License-Identifier: MPL-2.0
//
// Texts of the list of programs in three languages; Plasma has no catalogue for our parts.
.pragma library

// A list: the forms for 1, 2 to 4 and 5 (English: 1 and the rest).
var words = {
    settings: { en: "Programs", ru: "Программы", uk: "Програми" },
    onlyDesktop: { en: "Only windows of this desktop", ru: "Только окна этого рабочего стола", uk: "Лише вікна цієї стільниці" },
    onlyScreen: { en: "Only windows of this screen", ru: "Только окна этого экрана", uk: "Лише вікна цього екрана" },
    showPictures: { en: "Show pictures of windows", ru: "Показывать, что в окнах", uk: "Показувати, що у вікнах" },

    windows: { en: ["%1 window", "%1 windows"], ru: ["%1 окно", "%1 окна", "%1 окон"], uk: ["%1 вікно", "%1 вікна", "%1 вікон"] },
    notices: {
        en: ["%1 notice", "%1 notices"], ru: ["%1 уведомление", "%1 уведомления", "%1 уведомлений"],
        uk: ["%1 сповіщення", "%1 сповіщення", "%1 сповіщень"]
    },
    starting: { en: "starting", ru: "запускается", uk: "запускається" },
    done: { en: "%1 % done", ru: "готово %1 %", uk: "готово %1 %" },
    answer: { en: "needs an answer", ru: "просит ответа", uk: "просить відповіді" },
    inUse: { en: "in use", ru: "в работе", uk: "у роботі" },

    more: { en: ["%1 more program", "%1 more programs"], ru: ["Ещё %1 программа", "Ещё %1 программы", "Ещё %1 программ"],
            uk: ["Ще %1 програма", "Ще %1 програми", "Ще %1 програм"] },
    moreTitle: { en: "More programs", ru: "Ещё программы", uk: "Ще програми" },

    recent: { en: "Opened last", ru: "Недавние", uk: "Нещодавні" },
    newWindow: { en: "New window", ru: "Новое окно", uk: "Нове вікно" },
    start: { en: "Open", ru: "Открыть", uk: "Відкрити" },
    pin: { en: "Keep on the panel", ru: "Закрепить на панели", uk: "Закріпити на панелі" },
    unpin: { en: "Remove from the panel", ru: "Открепить от панели", uk: "Відкріпити від панелі" },
    hide: { en: "Hide", ru: "Свернуть", uk: "Згорнути" },
    show: { en: "Show", ru: "Показать", uk: "Показати" },
    close: { en: "Close", ru: "Закрыть", uk: "Закрити" },
    closeAll: { en: ["Close the window", "Close all %1 windows"], ru: ["Закрыть окно", "Закрыть все %1 окна", "Закрыть все %1 окон"],
                uk: ["Закрити вікно", "Закрити всі %1 вікна", "Закрити всі %1 вікон"] },
    closeWindow: { en: "Close “%1”", ru: "Закрыть «%1»", uk: "Закрити «%1»" },
    configure: { en: "Settings of the list…", ru: "Настроить список…", uk: "Налаштувати список…" }
};

function form(language, n) {
    if (language === "en") {
        return n === 1 ? 0 : 1;
    }
    const ten = n % 10, hundred = n % 100;
    return ten === 1 && hundred !== 11 ? 0 : ten >= 2 && ten <= 4 && (hundred < 12 || hundred > 14) ? 1 : 2;
}

function say(key, language, value) {
    const known = ["en", "ru", "uk"].includes(String(language).slice(0, 2)) ? String(language).slice(0, 2) : "en";
    const word = words[key][known];
    return (Array.isArray(word) ? word[form(known, value)] : word).replace("%1", value);
}
