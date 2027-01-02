// SPDX-License-Identifier: MPL-2.0
//
// Texts of the film slot in three languages; Plasma has no catalogue for our parts.
.pragma library

var words = {
    settings: { en: "Film slot", ru: "Место фильма", uk: "Місце фільму" },
    showUnfinished: { en: "Show unfinished films", ru: "Показывать недосмотренное", uk: "Показувати недодивлене" },
    showPlaying: { en: "Show what is playing", ru: "Показывать, что играет", uk: "Показувати, що грає" },

    left: { en: "%1 min left", ru: "осталось %1 мин", uk: "залишилося %1 хв" },
    minutes: { en: "%1 min", ru: "%1 мин", uk: "%1 хв" },
    library: { en: "Library", ru: "Медиатека", uk: "Медіатека" },
    librarySub: { en: "Films, shows, music", ru: "Фильмы, сериалы, музыка", uk: "Фільми, серіали, музика" },
    add: { en: "Add films", ru: "Добавить фильмы", uk: "Додати фільми" },
    addSub: { en: "From a disk or the network", ru: "С диска или из сети", uk: "З диска або з мережі" },

    play: { en: "Play", ru: "Смотреть", uk: "Дивитися" },
    resume: { en: "Play", ru: "Играть", uk: "Грати" },
    pause: { en: "Pause", ru: "Пауза", uk: "Пауза" },
    back: { en: "10 seconds back", ru: "Назад на 10 секунд", uk: "Назад на 10 секунд" },
    forward: { en: "10 seconds forward", ru: "Вперёд на 10 секунд", uk: "Вперед на 10 секунд" },
    previous: { en: "Previous", ru: "Предыдущее", uk: "Попереднє" },
    next: { en: "Next", ru: "Следующее", uk: "Наступне" },
    full: { en: "Full screen", ru: "На весь экран", uk: "На весь екран" },
    position: { en: "Position", ru: "Место", uk: "Місце" },
    ends: { en: "ends at %1", ru: "закончится в %1", uk: "закінчиться о %1" },
    paused: { en: "paused", ru: "на паузе", uk: "на паузі" },
    volume: { en: "Volume %1 %", ru: "Громкость %1 %", uk: "Гучність %1 %" },
    open: { en: "Open in Kinolune", ru: "Открыть в Kinolune", uk: "Відкрити в Kinolune" }
};

function say(key, language, value) {
    const short = String(language).slice(0, 2);
    return (words[key][short] ?? words[key].en).replace("%1", value);
}
