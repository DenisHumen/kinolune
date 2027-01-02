// SPDX-License-Identifier: MPL-2.0
//
// Texts of the panel that are not a name of an applet. Plasma has no catalogue for our parts, and
// three languages are few enough to stand side by side.
.pragma library

var words = {
    view: { en: "Panel view: %1", ru: "Вид панели: %1", uk: "Вигляд панелі: %1" },
    look: { en: "Kinolune look: glass, colours, wallpaper…", ru: "Оформление: стекло, цвет, обои…", uk: "Оформлення: скло, колір, шпалери…" }
};

function say(key, language) {
    const short = String(language).slice(0, 2);
    return words[key][short] ?? words[key].en;
}
