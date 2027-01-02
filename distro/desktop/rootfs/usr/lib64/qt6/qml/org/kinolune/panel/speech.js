// SPDX-License-Identifier: MPL-2.0
//
// Texts of our applets: Plasma has no catalogue for them. An applet keeps its own table
// { key: [en, ru, uk] } beside itself; a text with a count has the forms of its language instead.
.pragma library

function index(language) {
    return Math.max(0, ["en", "ru", "uk"].indexOf(String(language).slice(0, 2)));
}

// One, few, many; for English one and many.
function form(count, language) {
    const tens = count % 100, ones = count % 10;
    if (index(language) === 0) {
        return count === 1 ? 0 : 1;
    }
    return tens >= 11 && tens <= 14 ? 2 : ones === 1 ? 0 : ones >= 2 && ones <= 4 ? 1 : 2;
}

// say(words, "ru_RU", "left", 5): the word, %1 and %2 in it are the other arguments; the first
// number chooses the form.
function say(words, language, key, ...values) {
    let text = words[key]?.[index(language)];
    if (text === undefined) {
        console.warn("no text", key);
        return key;
    }
    if (Array.isArray(text)) {
        text = text[Math.min(text.length - 1, form(values[0], language))];
    }
    values.forEach((value, i) => text = text.replace(`%${i + 1}`, () => value));
    return text;
}
