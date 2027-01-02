// SPDX-License-Identifier: MPL-2.0
// The words of the settings page. Names of the colours are those of the folders with films.
pragma Singleton
import QtQuick

QtObject {
    readonly property string language: {
        const name = Qt.locale().name.slice(0, 2);
        return name === "ru" || name === "uk" ? name : "en";
    }

    function has(key: string): bool {
        return key in words;
    }

    function get(key: string): string {
        return words[key]?.[language] ?? key;
    }

    readonly property var words: ({
            colour: {
                en: "Colour:",
                ru: "Цвет:",
                uk: "Колір:"
            },
            movement: {
                en: "Movement:",
                ru: "Движение:",
                uk: "Рух:"
            },
            moving: {
                en: "The moon moves",
                ru: "Луна движется",
                uk: "Місяць рухається"
            },
            speed: {
                en: "Speed:",
                ru: "Скорость:",
                uk: "Швидкість:"
            },
            slow: {
                en: "Slower",
                ru: "Медленнее",
                uk: "Повільніше"
            },
            normal: {
                en: "Normal",
                ru: "Обычная",
                uk: "Звичайна"
            },
            fast: {
                en: "Faster",
                ru: "Быстрее",
                uk: "Швидше"
            },
            graphite: {
                en: "Graphite",
                ru: "Графит",
                uk: "Графіт"
            },
            violet: {
                en: "Grey violet",
                ru: "Серо-фиолетовый",
                uk: "Сіро-фіолетовий"
            },
            silver: {
                en: "Silver",
                ru: "Серебро",
                uk: "Срібло"
            },
            rests: {
                en: "The moon stops by itself when windows cover the desktop, during a film or a game, on battery and while the screen is locked.",
                ru: "Луна сама останавливается, когда окна закрывают рабочий стол, во время фильма или игры, при работе от батареи и на заблокированном экране.",
                uk: "Місяць сам зупиняється, коли вікна закривають стільницю, під час фільму чи гри, при роботі від батареї та на заблокованому екрані."
            },
            nofilm: {
                en: "This version of the system has no moving picture yet.",
                ru: "В этой версии системы движущейся картинки ещё нет.",
                uk: "У цій версії системи рухомого зображення ще немає."
            },
            nocard: {
                en: "The moon stays still: this computer draws the desktop without a graphics card.",
                ru: "Луна неподвижна: рабочий стол рисуется без видеокарты.",
                uk: "Місяць нерухомий: стільниця малюється без відеокарти."
            },
            motion: {
                en: "The moon stays still: animations are turned off in System Settings.",
                ru: "Луна неподвижна: анимация выключена в «Параметрах системы».",
                uk: "Місяць нерухомий: анімацію вимкнено в «Системних параметрах»."
            },
            battery: {
                en: "The moon stays still until the computer is plugged in.",
                ru: "Луна неподвижна, пока компьютер не подключён к сети.",
                uk: "Місяць нерухомий, доки комп'ютер не під'єднано до мережі."
            },
            saving: {
                en: "The moon stays still while power saving is on.",
                ru: "Луна неподвижна, пока включена экономия энергии.",
                uk: "Місяць нерухомий, доки увімкнено заощадження енергії."
            }
        })
}
