// SPDX-License-Identifier: MPL-2.0
//
// What the menu of the panel makes of the answers of KRunner and of the files of the app, without
// Plasma: QT_QPA_PLATFORM=offscreen qml-qt6 search_test.qml
import QtQml

import "../../rootfs/usr/share/plasma/plasmoids/org.kinolune.launcher/contents/ui/search.js" as Search
import "../../rootfs/usr/share/plasma/plasmoids/org.kinolune.launcher/contents/ui/words.js" as Words

QtObject {
    property int bad: 0
    function same(what, got, want) {
        if (JSON.stringify(got) !== JSON.stringify(want)) {
            bad++;
            console.warn(`FAIL: ${what}: ${JSON.stringify(got)}, not ${JSON.stringify(want)}`);
        }
    }
    function names(text, found) {
        const all = Object.assign({ films: [], programs: [], files: [], settings: [], sum: [] }, found);
        for (const kind in all) {
            all[kind] = all[kind].map(t => typeof t === "string" ? { kind: kind, title: t } : t);
        }
        return Search.rows(text, all).map(r => (r.head ? r.head + ":" : "") + (r.title || r.kind));
    }
    Component.onCompleted: {
        const on = (title, text) => Search.pieces(title, text).map(p => p.on ? "[" + p.text + "]" : p.text).join("");
        same("one piece", on("Spectacle", "sp"), "[Sp]ectacle");
        same("two words", on("Spring (2019).mkv", "2019 spr"), "[Spr]ing ([2019]).mkv");
        same("where a word begins", on("Tears of Steel", "s"), "Tears of [S]teel");
        same("nothing", on("Konsole", "sp"), "Konsole");
        same("another alphabet", on("Системный монитор", "МОН"), "Системный [мон]итор");
        same("markup stays text", on("<b>x</b>", "b"), "<[b]>x</b>");
        same("a letter that grows", on("İstanbul", "ist"), "İstanbul");
        same("empty", Search.pieces("", "x"), []);

        same("order", names("s", { films: ["Sintel"], programs: ["Spectacle"], files: ["s.txt"], settings: ["Sound"] }),
            ["films:Sintel", "programs:Spectacle", "files:s.txt", "settings:Sound", "look"]);
        same("a setting by its name before files by their text", names("sound", { files: ["old sound.txt"], settings: ["Sound"] }),
            ["settings:Sound", "files:old sound.txt", "look"]);
        same("words nobody sees do not count", names("sp", { programs: ["Spectacle", "Konsole"] }), ["programs:Spectacle", "look"]);
        same("unless there is nothing else", names("browser", { programs: ["Firefox"] }), ["programs:Firefox", "look"]);
        same("the second line counts", names("браузер", { programs: [{ title: "Firefox", sub: "Веб-браузер" }, "Konsole"] }), ["programs:Firefox", "look"]);
        same("the beginning of a word goes first", names("s", { programs: ["Konsole", "Spectacle"] }), ["programs:Spectacle", "Konsole", "look"]);
        same("films", ["f", "st", "of steel", "ears", "tears-of", "сти"].map(t => Search.starts("Tears of Steel", t)), [false, true, true, false, false, false]);
        same("films in brackets", Search.starts("Дюна (Часть 2)", "ча 2"), true);
        same("a sum is first", names("2+2", { sum: ["4"], files: ["2+2.txt"] }), ["sum:4", "files:2+2.txt", "look"]);
        same("nothing found", names("zzz", {}), ["look"]);
        same("not too many", names("a", { files: Array.from({ length: 20 }, (_, i) => "a" + i) }).length, 6);

        const film = { id: "1", title: "Sintel", line: null, part: 0.5, minutes: 8, picture: "/p/a b#.png", link: "kinolune://play/1" };
        same("a film", Search.titles({ titles: [film] }), [{ title: "Sintel", line: "", part: 0.5, minutes: 8, picture: "file:///p/a%20b%23.png", link: "kinolune://play/1" }]);
        same("nothing is known but the title", Search.titles({ titles: [{ title: "X", link: "kinolune://item/x", part: null, minutes: null, picture: null }] }),
            [{ title: "X", line: "", part: 0, minutes: 0, picture: "", link: "kinolune://item/x" }]);
        same("only links of the app", Search.titles({ titles: [Object.assign({}, film, { link: "file:///etc/passwd" }), Object.assign({}, film, { link: 5 }), null] }), []);
        same("three at most", Search.titles({ titles: [film, film, film, film] }).length, 3);
        same("another version", Search.read('{"version":2,"titles":[]}', 1), null);
        same("half a file", Search.read('{"version":1,"tit', 1), null);
        same("no file", Search.titles(Search.read("", 1)), []);

        for (const key in Words.words) {
            for (const language of ["en", "ru", "uk"]) {
                same(`a word for ${key} in ${language}`, (Words.words[key][language] ?? "") !== "", true);
            }
        }
        same("a value in a text", Words.say("look", "en_GB", "$& %1"), "Look for “$& %1” in Kinolune");
        console.warn(bad === 0 ? "the search is right" : `${bad} wrong`);
        Qt.exit(bad === 0 ? 0 : 1);
    }
}
