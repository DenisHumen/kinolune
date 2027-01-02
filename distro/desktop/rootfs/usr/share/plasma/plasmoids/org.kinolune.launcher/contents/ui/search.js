// SPDX-License-Identifier: MPL-2.0
//
// What the results of the menu are made of, without any part of Plasma, so that qml can test it:
// distro/desktop/tests/panel/search_test.qml.
.pragma library

function parts(text) {
    return String(text).toLocaleLowerCase().split(/\s+/).filter(p => p !== "");
}
// The title in pieces, so that the found letters can stand out. Pieces and not markup: a name of a
// file or a film never becomes a part of the page.
function pieces(title, text) {
    title = String(title);
    const low = title.toLocaleLowerCase();
    const on = new Array(title.length).fill(false);
    if (low.length === title.length) { // a letter that grows in lower case would shift the rest
        for (const part of parts(text)) {
            let at = low.indexOf(part);
            for (let i = at; i >= 0; i = low.indexOf(part, i + 1)) { // rather where a word begins
                if (i === 0 || /[\s.,:;()<>\[\]«»"'_/-]/.test(low[i - 1])) {
                    at = i;
                    break;
                }
            }
            for (let i = at; at >= 0 && i < at + part.length; i++) {
                on[i] = true;
            }
        }
    }
    const out = [];
    for (let i = 1, from = 0; i <= title.length; i++) {
        if (i === title.length || on[i] !== on[from]) {
            out.push({ text: title.slice(from, i), on: on[from] });
            from = i;
        }
    }
    return out;
}
function holds(title, text) {
    const low = String(title).toLocaleLowerCase(), all = parts(text);
    return all.length > 0 && all.every(p => low.includes(p));
}
function begins(title, text) {
    return String(title).toLocaleLowerCase().startsWith(String(text).trim().toLocaleLowerCase());
}
// A sign of the panel for an icon of a kind of file.
function sign(icon) {
    icon = String(icon);
    return /^video/.test(icon) ? "movie" : /^audio/.test(icon) ? "music" : /^image/.test(icon) ? "picture"
        : /folder|directory/.test(icon) ? "folder" : /zip|tar|archive|compress|package/.test(icon) ? "archive" : "file";
}
// Every part begins a word: "f" is Firefox, not Tears of Steel.
function starts(title, text) {
    const words = String(title).toLocaleLowerCase().split(/[\s.,:;()<>\[\]«»"'_/-]+/), all = parts(text);
    return all.length > 0 && all.every(p => words.some(w => w.startsWith(p)) || p.length > 2 && begins(title, p));
}
// A runner also finds programs by words nobody sees. What is in the name counts first, then the
// second line, and the rest only when there is nothing else.
function named(rows, text) {
    const name = rows.filter(r => holds(r.title, text));
    if (name.length) {
        return [...name.filter(r => starts(r.title, text)), ...name.filter(r => !starts(r.title, text))];
    }
    const good = rows.filter(r => holds(r.title + " " + (r.sub ?? ""), text));
    return good.length ? good : rows;
}
// Groups in the order of the design: films, programs, files, settings. Settings that begin with
// what was typed go before files that only have it somewhere, and a sum goes before everything.
// The first row of a group carries its heading.
function rows(text, found) {
    const groups = [["films", found.films.slice(0, 3)], ["programs", named(found.programs, text).slice(0, 5)]];
    const byName = found.files.filter(f => holds(f.title, text));
    const files = ["files", (byName.length ? byName : found.files).slice(0, 5)], settings = ["settings", found.settings.slice(0, 5)];
    const ahead = settings[1].some(s => begins(s.title, text)) && !files[1].some(f => begins(f.title, text));
    groups.push(...(ahead ? [settings, files] : [files, settings]));
    if (found.sum.length) {
        groups.unshift(["sum", found.sum.slice(0, 1)]);
    }
    groups.push(["", [{ kind: "look", title: "" }]]);
    const out = [];
    for (const [group, all] of groups) {
        all.forEach((row, i) => out.push(Object.assign({}, row, { head: i === 0 ? group : "" })));
    }
    return out;
}
// What a file of the app says; anything else counts as no file at all.
function read(text, version) {
    try {
        const value = JSON.parse(text);
        return value && value.version === version ? value : null;
    } catch (e) {
        return null;
    }
}
function titles(value) {
    if (!value || !Array.isArray(value.titles)) {
        return [];
    }
    return value.titles.filter(t => t && typeof t.title === "string" && /^kinolune:\/\/[a-z]+\//.test(t.link)).slice(0, 3).map(t => ({
        title: t.title,
        line: typeof t.line === "string" ? t.line : "",
        part: typeof t.part === "number" ? Math.max(0, Math.min(1, t.part)) : 0,
        minutes: typeof t.minutes === "number" && t.minutes > 0 ? Math.round(t.minutes) : 0,
        picture: typeof t.picture === "string" && t.picture.startsWith("/") ? "file://" + t.picture.split("/").map(encodeURIComponent).join("/") : "",
        link: t.link
    }));
}
