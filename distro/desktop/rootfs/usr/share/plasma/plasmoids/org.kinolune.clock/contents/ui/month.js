// SPDX-License-Identifier: MPL-2.0
.pragma library

// The days of a month in whole weeks: [{day, month, year, inside, today}]. "first" is the day a
// week begins with, 0 is Sunday, as in Qt and JavaScript.
function days(year, month, first, now) {
    const lead = (new Date(year, month, 1).getDay() - first + 7) % 7;
    const count = Math.ceil((lead + new Date(year, month + 1, 0).getDate()) / 7) * 7;
    return Array.from({ length: count }, (_, i) => {
        const date = new Date(year, month, 1 - lead + i);
        return {
            day: date.getDate(), month: date.getMonth(), year: date.getFullYear(), inside: date.getMonth() === month,
            today: date.toDateString() === now.toDateString()
        };
    });
}
