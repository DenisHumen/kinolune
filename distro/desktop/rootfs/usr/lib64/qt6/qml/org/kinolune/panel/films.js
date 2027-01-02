// SPDX-License-Identifier: MPL-2.0
//
// What is taken from continue.json of our app: clients/flutter/app/lib/platform/desktop_panel.dart
// describes the file, distro/desktop/tests/panel/search_test.qml tests this.
.pragma library

function titles(value) {
    return Array.from(value.titles ?? []).filter(t => t && typeof t.title === "string" && /^kinolune:\/\/[a-z]+\//.test(t.link)).slice(0, 3).map(t => ({
        id: String(t.id ?? ""),
        title: t.title,
        line: typeof t.line === "string" ? t.line : "",
        part: typeof t.part === "number" ? Math.max(0, Math.min(1, t.part)) : 0,
        minutes: typeof t.minutes === "number" && t.minutes > 0 ? Math.round(t.minutes) : 0,
        picture: typeof t.picture === "string" && t.picture.startsWith("/") ? "file://" + t.picture.split("/").map(encodeURIComponent).join("/") : "",
        link: t.link
    }));
}
