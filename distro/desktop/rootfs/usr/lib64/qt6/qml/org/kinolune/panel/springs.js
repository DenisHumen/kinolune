// SPDX-License-Identifier: MPL-2.0
//
// Springs of the panel (DSN-079). A spring keeps its speed when it gets another target, so a
// motion that is turned back half way turns back without a jump. The step is exact: at 30 or at
// 144 frames a second it is the same motion, and a late frame cannot blow it up.
.pragma library

function at(value) {
    return { x: value, v: 0, to: value };
}

// response: seconds of one swing, damping: 1 is without overshoot, 0.8 goes over by 1.5 %.
function step(spring, seconds, response, damping) {
    const w = 2 * Math.PI / response, z = Math.min(damping, 0.9999);
    const wd = w * Math.sqrt(1 - z * z);
    const a = spring.x - spring.to, b = (spring.v + z * w * a) / wd;
    const e = Math.exp(-z * w * seconds), c = Math.cos(wd * seconds), s = Math.sin(wd * seconds);
    spring.x = spring.to + e * (a * c + b * s);
    spring.v = e * ((b * wd - z * w * a) * c - (a * wd + z * w * b) * s);
    if (Math.abs(spring.x - spring.to) < 0.04 && Math.abs(spring.v) < 2) {
        settle(spring);
    }
}

function settle(spring) {
    spring.x = spring.to;
    spring.v = 0;
}

function still(spring) {
    return spring.v === 0 && spring.x === spring.to;
}
