// SPDX-License-Identifier: MPL-2.0
//
// Texts of the menu in the three languages of the panel (section 15 of its design).
.pragma library

var words = {
    field: { en: "Film, program, file or setting", ru: "Фильм, программа, файл или настройка", uk: "Фільм, програма, файл або налаштування" },
    clear: { en: "Clear", ru: "Очистить", uk: "Очистити" },
    "continue": { en: "Continue watching", ru: "Продолжить просмотр", uk: "Продовжити перегляд" },
    films: { en: "Films", ru: "Фильмы", uk: "Фільми" },
    shows: { en: "Shows", ru: "Сериалы", uk: "Серіали" },
    music: { en: "Music", ru: "Музыка", uk: "Музика" },
    left: { en: "%1 min left", ru: "осталось %1 мин", uk: "залишилося %1 хв" },
    programs: { en: "Programs", ru: "Программы", uk: "Програми" },
    pinned: { en: "Pinned", ru: "Закреплённые", uk: "Закріплені" },
    all: { en: "All", ru: "Все", uk: "Усі" },
    isNew: { en: "new", ru: "новая", uk: "нова" },
    nonePinned: { en: "Nothing is pinned. Press a program in “All” with the right button", ru: "Ничего не закреплено. Нажмите правой кнопкой на программу в разделе «Все»", uk: "Нічого не закріплено. Натисніть правою кнопкою на програму в розділі «Усі»" },
    noPrograms: { en: "The list of programs does not load. Search opens with Alt+Space", ru: "Список программ не загрузился. Поиск открывается клавишами Alt+Пробел", uk: "Список програм не завантажився. Пошук відкривається клавішами Alt+Пробіл" },
    lock: { en: "Lock", ru: "Заблокировать", uk: "Заблокувати" },
    leave: { en: "Shut down", ru: "Завершение работы", uk: "Завершення роботи" },
    leaveMore: { en: "Shut down, restart, sleep or log out", ru: "Выключить, перезагрузить, усыпить или выйти", uk: "Вимкнути, перезавантажити, приспати або вийти" },
    account: { en: "Settings of the account", ru: "Настройки учётной записи", uk: "Налаштування облікового запису" },
    files: { en: "Files", ru: "Файлы", uk: "Файли" },
    settings: { en: "Settings", ru: "Настройки", uk: "Налаштування" },
    sum: { en: "Calculator", ru: "Калькулятор", uk: "Калькулятор" },
    look: { en: "Look for “%1” in Kinolune", ru: "Искать «%1» в Kinolune", uk: "Шукати «%1» у Kinolune" },
    lookMore: { en: "Films, shows and music", ru: "Фильмы, сериалы и музыка", uk: "Фільми, серіали та музика" },
    enterWatch: { en: "Enter to watch", ru: "Enter — смотреть", uk: "Enter — дивитися" },
    enterOpen: { en: "Enter to open", ru: "Enter — открыть", uk: "Enter — відкрити" },
    enterCopy: { en: "Enter to copy", ru: "Enter — скопировать", uk: "Enter — скопіювати" },
    choose: { en: "↑ ↓ choose", ru: "↑ ↓ выбрать", uk: "↑ ↓ вибрати" },
    actions: { en: "Tab for actions", ru: "Tab — действия", uk: "Tab — дії" },
    close: { en: "Esc to close", ru: "Esc — закрыть", uk: "Esc — закрити" },
    pin: { en: "Pin in the menu", ru: "Закрепить в меню", uk: "Закріпити в меню" },
    unpin: { en: "Unpin from the menu", ru: "Открепить от меню", uk: "Відкріпити від меню" },
    pinPanel: { en: "Pin to the panel", ru: "Закрепить на панели", uk: "Закріпити на панелі" },
    unpinPanel: { en: "Unpin from the panel", ru: "Открепить от панели", uk: "Відкріпити від панелі" },
    earlier: { en: "Move back", ru: "Переместить назад", uk: "Перемістити назад" },
    later: { en: "Move forward", ru: "Переместить вперёд", uk: "Перемістити вперед" },
    edit: { en: "Edit the list of programs…", ru: "Изменить список программ…", uk: "Змінити список програм…" }
};

function say(key, language, value) {
    const word = words[key][String(language).slice(0, 2)] ?? words[key].en;
    return value === undefined ? word : word.replace("%1", () => value);
}
