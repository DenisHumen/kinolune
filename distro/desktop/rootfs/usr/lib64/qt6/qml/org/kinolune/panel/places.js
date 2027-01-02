// SPDX-License-Identifier: MPL-2.0
//
// Where the blocks of the panel stand (DSN-079). Only numbers: a view, the blocks and the width
// go in, the places and the plates come out. tests/panel/places_test.js runs it without a screen.
.pragma library

// blocks: [{role, sizes: [width at each step of leaving], least: narrowest of the last step, grain}]
// before: what the last call answered, so that a part that left comes back with room to spare.
// The JavaScript of Qt has no flat().
function join(lists) {
    return [].concat(...lists);
}

function place(view, blocks, width, height, before) {
    // Lists of a QML object are not quite lists of JavaScript.
    const laid = Array.from(view.plates, roles => Array.from(roles)), levels = {};
    const order = [];
    for (const zone of ["left", "middle", "right"]) {
        order.push(join(Array.from(view.zones[zone], role => blocks.filter(b => b.role === role))));
    }
    // A widget that a person added stands before the state of the computer.
    const known = join(order);
    order[2] = blocks.filter(b => !known.includes(b)).concat(order[2]);
    for (const block of blocks) {
        levels[block.id] = 0;
    }
    const plates = new Map();
    for (const zone of order) {
        // From right to left: a widget of somebody else shares the plate of its right neighbour.
        for (let i = zone.length - 1, last = 0; i >= 0; i--) {
            const at = laid.findIndex(roles => roles.includes(zone[i].role));
            last = at >= 0 ? at : last;
            plates.set(zone[i], last);
        }
    }
    const room = {};
    const size = block => room[block.id] ?? block.sizes[Math.min(levels[block.id], block.sizes.length - 1)];
    const between = (a, b) => plates.get(a) === plates.get(b) ? view.gap : view.plateGap + 2 * view.padding;
    const long = zone => zone.reduce((sum, b, i) => sum + size(b) + (i ? between(zone[i - 1], b) : 0), 0);
    const inner = width - 2 * view.padding;
    // Two zones on one plate stay 16 apart, on two plates the plates do.
    const apart = (a, b) => a.length && b.length ? view.zoneGap + (plates.get(a[a.length - 1]) === plates.get(b[0]) ? 0 : 2 * view.padding) : 0;
    const filled = order.filter(zone => zone.length);
    const need = () => order.reduce((sum, zone) => sum + long(zone), 0) + filled.slice(1).reduce((sum, zone, i) => sum + apart(filled[i], zone), 0);

    let steps = 0;
    for (const [role, level] of Array.from(view.leaving, pair => Array.from(pair))) {
        // What has left comes back with 24 to spare, or it would blink at one width.
        const spare = before && steps < before.steps ? 24 : 0;
        if (need() + spare <= inner) {
            break;
        }
        steps++;
        for (const block of blocks.filter(b => b.role === role)) {
            levels[block.id] = Math.max(levels[block.id], level);
        }
    }
    // The last thing that gives way is the list of programs: it gets what is left and folds.
    const over = need() - inner;
    const folding = over > 0 ? blocks.find(b => b.role === view.folding) : undefined;
    if (folding) {
        const grain = folding.grain ?? 1, left = size(folding) - over - folding.least;
        room[folding.id] = folding.least + Math.max(0, Math.floor(left / grain) * grain);
    }

    const at = {};
    const walk = (zone, from) => zone.forEach((b, i) => {
        from += i ? between(zone[i - 1], b) : 0;
        at[b.id] = from;
        from += size(b);
    });
    const [left, middle, right] = order;
    const leftEnd = view.padding + long(left), rightStart = width - view.padding - long(right);
    walk(left, view.padding);
    walk(right, rightStart);
    const from = left.length ? leftEnd + apart(left, middle) : view.padding;
    const to = (right.length ? rightStart - apart(middle, right) : width - view.padding) - long(middle);
    walk(middle, Math.round(Math.max(from, Math.min(to, (width - long(middle)) / 2))));

    const line = join(order);
    return {
        steps: steps,
        blocks: line.map(b => ({ id: b.id, role: b.role, x: at[b.id], width: size(b), level: levels[b.id], room: room[b.id] ?? -1 })),
        drops: drops(line.map(b => ({ id: b.id, from: at[b.id], to: at[b.id] + size(b), plate: plates.get(b) })), view, width)
    };
}

// One drop for every block, also where several blocks lie on one plate: there the drops reach 32
// into each other and are one shape. So any plate can divide into any other.
function drops(line, view, width) {
    const reach = 32;
    return line.map((b, i) => {
        let first = i, last = i;
        while (first > 0 && line[first - 1].plate === b.plate) first--;
        while (last < line.length - 1 && line[last + 1].plate === b.plate) last++;
        const whole = view.plates.length === 0;
        const from = whole ? 0 : line[first].from - view.padding, to = whole ? width : line[last].to + view.padding;
        let left = first === i ? from : Math.max(from, (line[i - 1].to + b.from) / 2 - reach);
        let right = last === i ? to : Math.min(to, (b.to + line[i + 1].from) / 2 + reach);
        // Behind a short first block the next drop goes to the end as well: its square end would
        // show in the round corner while the corners grow.
        left = left - from < 2 * reach ? from : left;
        right = to - right < 2 * reach ? to : right;
        return {
            id: b.id, left: left, right: right,
            radiusLeft: left === from ? view.radius : 0, radiusRight: right === to ? view.radius : 0
        };
    });
}

// The same drops as one plate from side to side, for a window that lies over the whole screen.
function shelf(placed, width, margin) {
    const whole = { plates: [], padding: 0, radius: 0 };
    return drops(placed.blocks.map(b => ({ id: b.id, from: b.x, to: b.x + b.width, plate: 0 })), whole, width).map(d => ({
        id: d.id, left: d.left === 0 ? -margin : d.left, right: d.right === width ? width + margin : d.right, radiusLeft: 0, radiusRight: 0
    }));
}
